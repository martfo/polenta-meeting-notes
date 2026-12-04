"""A vault shared by two Macs.

A sync tool (Syncthing) copies each meeting's text files between the Macs:
meeting.md, transcript.md, notes.md, segments.json and assets/. The database,
the search index and the audio stay on the Mac that made them. So each Mac
must find, on its own, the meetings the other Mac added, changed or deleted.

scan_vault does that, at start-up, on a timer while the queue is idle, and
when the user asks for a rescan:

- a meeting folder with no row in this Mac's database is imported from its
  files, with origin 'imported' and no audio, which is a normal state;
- a known meeting whose files changed is brought up to date: from meeting.md
  when meeting.md changed (title, date, folder, attendees, and for an imported
  meeting its summary state), and the speaker names when transcript.md
  changed. A meeting this Mac made never takes its processing or summary
  state from the files: this Mac's database is the truth for those;
- a known meeting with no synced file left was deleted on the other Mac. Once
  two scans a minute apart agree, it is removed here too, and what is left of
  its folder (on the recording Mac, the audio) goes to the Trash.

The scan never writes a meeting's files: a write would only sync back to the
other Mac. It reads, then changes this Mac's database, on a connection of its
own so that a failed scan rolls back only its own changes. The caller updates
the search index from the result.

Files the sync tool makes for itself (conflict copies, temporary files, its
marker folders) are never read as meetings."""

from __future__ import annotations

import json
import logging
import re
import shutil
import sqlite3
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

from meetingnotes.storage import meetings as m
from meetingnotes.storage.db import PROCESSING_STATUSES, SUMMARY_STATUSES, open_db, utcnow
from meetingnotes.storage.vault import Vault

log = logging.getLogger("meetingnotes.vault_sync")

SYNCED_FILES = ("meeting.md", "transcript.md", "notes.md", "segments.json")
# A meeting whose processing has finished on the Mac that recorded it.
FINAL_STATUSES = {"ready", "needs_attention", "failed"}
IN_PROGRESS = PROCESSING_STATUSES - FINAL_STATUSES
# A file that arrived this recently may be one of several still arriving.
SETTLE_SECONDS = 30.0
# A meeting must look deleted on two scans at least this far apart.
CONFIRM_REMOVAL_SECONDS = 60.0
# Removals in any 24 hours above max(REMOVAL_FLOOR, a fifth of the vault)
# are held back: that many deletes points at a broken or emptied folder, not
# at the user. Each removal goes to the Trash, so even an allowed one can be
# undone.
REMOVAL_WINDOW_SECONDS = 24 * 3600
REMOVAL_FLOOR = 5

_ID_PREFIX = re.compile(r"^(\d{4}-\d{2}-\d{2})_(\d{2})(\d{2})_(.+)$")
_TURN_HEAD = re.compile(r"^\*\*\[\d{2}:\d{2}:\d{2}\] (.+?)\*\*$", re.MULTILINE)


@dataclass
class ScanResult:
    imported: list[str] = field(default_factory=list)
    updated: list[str] = field(default_factory=list)
    removed: list[str] = field(default_factory=list)
    # Removals held back by the guard against mass deletes.
    held: list[str] = field(default_factory=list)

    @property
    def to_index(self) -> list[str]:
        return self.imported + self.updated

    def as_dict(self) -> dict[str, Any]:
        return {"imported": len(self.imported), "updated": len(self.updated),
                "removed": len(self.removed), "held": len(self.held)}


def is_sync_artifact(name: str) -> bool:
    """A file or folder the sync tool (or Finder) made, never a meeting:
    conflict copies, temporary files, marker folders, hidden files."""
    return (
        name.startswith(".")
        or ".sync-conflict-" in name
        or (name.startswith("~syncthing~") and name.endswith(".tmp"))
    )


def _synced_paths(vault: Vault, meeting_id: str) -> dict[str, Path]:
    meeting_dir = vault.meeting_dir(meeting_id)
    paths: dict[str, Path] = {}
    if not meeting_dir.is_dir():
        return paths
    for name in SYNCED_FILES:
        if (meeting_dir / name).is_file():
            paths[name] = meeting_dir / name
    assets = vault.assets_dir(meeting_id)
    if assets.is_dir():
        for path in sorted(assets.iterdir()):
            if path.is_file() and not is_sync_artifact(path.name):
                paths[f"assets/{path.name}"] = path
    return paths


def snapshot(vault: Vault, meeting_id: str) -> dict[str, list[int]]:
    """Size and modification time of each synced file that exists."""
    files = {}
    for name, path in _synced_paths(vault, meeting_id).items():
        stat = path.stat()
        files[name] = [stat.st_size, stat.st_mtime_ns]
    return files


def _settling(vault: Vault, meeting_id: str, now: float) -> bool:
    """A synced file arrived in the last few seconds. The sync tool keeps the
    other Mac's modification time, so arrival shows in the change time."""
    newest = 0.0
    for path in _synced_paths(vault, meeting_id).values():
        stat = path.stat()
        newest = max(newest, stat.st_mtime, stat.st_ctime)
    return now - newest < SETTLE_SECONDS


def has_text(vault: Vault, meeting_id: str) -> bool:
    """The meeting folder holds something written: a summary, a transcript,
    segments, or notes."""
    meeting_dir = vault.meeting_dir(meeting_id)
    for name in ("meeting.md", "transcript.md", "segments.json"):
        if (meeting_dir / name).is_file():
            return True
    notes = vault.notes_path(meeting_id)
    return notes.is_file() and bool(notes.read_text().strip())


def _store_files(conn: sqlite3.Connection, meeting_id: str, files: dict) -> None:
    conn.execute("UPDATE meetings SET synced_files = ? WHERE id = ?",
                 (json.dumps(files, sort_keys=True), meeting_id))


# -- reading a meeting from its files ------------------------------------------


def _read_front(vault: Vault, meeting_id: str) -> dict[str, Any] | None:
    """The meeting.md front matter, {} without a meeting.md, or None when it
    does not parse (a half-written or hand-broken file: try again later)."""
    from meetingnotes.storage.frontmatter import read_meeting_md

    path = vault.meeting_md_path(meeting_id)
    if not path.is_file():
        return {}
    try:
        front, _ = read_meeting_md(path)
    except Exception:
        return None
    return front if isinstance(front, dict) else None


def _clock(value: Any) -> str | None:
    """A start time as HH:MM. YAML 1.1 can read an unquoted 14:30 as the
    number 870 (minutes in base 60), so both forms are accepted."""
    if isinstance(value, int):
        return f"{value // 60:02d}:{value % 60:02d}"
    if isinstance(value, str) and re.fullmatch(r"\d{1,2}:\d{2}", value.strip()):
        hours, minutes = value.strip().split(":")
        return f"{int(hours):02d}:{minutes}"
    return None


def _started_at(front: dict[str, Any], meeting_id: str, fallback: str | None) -> str:
    """The front matter's date and start time, in this Mac's time zone (the
    front matter carries no offset; both Macs are assumed to share one)."""
    date = front.get("date")
    clock = _clock(front.get("start_time"))
    if date is None or clock is None:
        match = _ID_PREFIX.match(meeting_id)
        if match:
            date, clock = match.group(1), f"{match.group(2)}:{match.group(3)}"
    if date is not None and clock is not None:
        try:
            moment = datetime.fromisoformat(f"{date}T{clock}").astimezone()
            return moment.isoformat(timespec="seconds")
        except ValueError:
            pass
    if fallback:
        return fallback
    return datetime.now().astimezone().isoformat(timespec="seconds")


def _title_from_id(meeting_id: str) -> str:
    match = _ID_PREFIX.match(meeting_id)
    rest = match.group(4) if match else meeting_id
    # A title slug has no underscores, so in "<mac>_<slug>" the part before
    # the last one is the Mac name.
    rest = rest.rsplit("_", 1)[-1]
    words = re.sub(r"-+", " ", rest).strip()
    return words[:1].upper() + words[1:] if words else "Meeting"


def speaker_names(vault: Vault, meeting_id: str) -> tuple[list[str], dict[str, str] | None]:
    """The diarised labels in segments.json, in order of first turn, and the
    name transcript.md shows for each one that differs from its label.
    transcript.md is rendered from segments.json one turn per run of one
    speaker, so its turn headings line up with the segment turns one to one.
    The names are None when they do not line up: then nothing is known."""
    from meetingnotes.pipeline.segments import load_segments
    from meetingnotes.storage.transcript import group_turns

    segments_path = vault.meeting_dir(meeting_id) / "segments.json"
    transcript_path = vault.transcript_path(meeting_id)
    if not segments_path.is_file():
        return [], None
    try:
        turns = group_turns(load_segments(segments_path).segments)
    except Exception:
        return [], None
    labels: list[str] = []
    for _, speaker, _ in turns:
        label = speaker or "Unknown speaker"
        if label not in labels:
            labels.append(label)
    if not transcript_path.is_file():
        return labels, None
    heads = _TURN_HEAD.findall(transcript_path.read_text())
    if len(heads) != len(turns):
        return labels, None
    names: dict[str, str] = {}
    for (_, speaker, _), shown in zip(turns, heads):
        label = speaker or "Unknown speaker"
        if shown != label:
            names.setdefault(label, shown)
    return labels, names


def _apply_speakers(conn: sqlite3.Connection, vault: Vault, meeting_id: str) -> None:
    """Make this Mac's speaker names match transcript.md. A name shown there
    was confirmed or chosen on the Mac that rendered it."""
    from meetingnotes.enrolment import assignments as asg

    labels, names = speaker_names(vault, meeting_id)
    if names is None:
        return
    shown = asg.display_names(conn, meeting_id)
    for label in labels:
        name = names.get(label)
        if label not in shown:
            conn.execute(
                """INSERT INTO meeting_speakers(meeting_id, diarised_label, display_name,
                       confirmed, assigned_by) VALUES (?, ?, ?, ?, ?)""",
                (meeting_id, label, name, 1 if name else 0, "manual" if name else None))
        elif shown[label] != (name or label):
            conn.execute(
                """UPDATE meeting_speakers SET display_name = ?, confirmed = ?
                   WHERE meeting_id = ? AND diarised_label = ?""",
                (name, 1 if name else 0, meeting_id, label))


def _apply_attendees(conn: sqlite3.Connection, meeting_id: str, front: dict) -> None:
    listed = front.get("attendees")
    if not isinstance(listed, list):
        return
    wanted = []
    for item in listed:
        if isinstance(item, dict) and item.get("name"):
            wanted.append((str(item["name"]), item.get("email") or None))
        elif isinstance(item, str) and item.strip():
            wanted.append((item.strip(), None))
    current = [(a["name"], a["email"]) for a in m.list_attendees(conn, meeting_id)]
    if current == wanted:
        return  # unchanged: keep the calendar flags of the rows already here
    conn.execute("DELETE FROM attendees WHERE meeting_id = ?", (meeting_id,))
    for name, email in wanted:
        conn.execute("INSERT INTO attendees(meeting_id, name, email) VALUES (?, ?, ?)",
                     (meeting_id, name, email))


def _folder_id(conn: sqlite3.Connection, name: Any) -> int | None:
    """The folder of that name, made if missing, without a commit. A name the
    app would refuse (empty, or nested) means no folder."""
    if not isinstance(name, str) or not name.strip() or "/" in name or "\\" in name:
        return None
    name = name.strip()
    row = conn.execute("SELECT id FROM folders WHERE name = ?", (name,)).fetchone()
    if row is not None:
        return row["id"]
    return conn.execute("INSERT INTO folders(name, created_at) VALUES (?, ?)",
                        (name, utcnow())).lastrowid


def _apply_front(conn: sqlite3.Connection, meeting_id: str,
                 front: dict[str, Any], imported: bool) -> None:
    """Bring this Mac's row in line with meeting.md: the fields a user edits,
    and for an imported meeting also the state the other Mac reached."""
    row = m.get_meeting(conn, meeting_id)
    updates: dict[str, Any] = {}
    title = front.get("title")
    if isinstance(title, str) and title.strip() and title.strip() != row["title"]:
        updates["title"] = title.strip()
    if front.get("date") is not None and front.get("start_time") is not None:
        started = _started_at(front, meeting_id, row["started_at"])
        if started[:16] != row["started_at"][:16]:
            updates["started_at"] = started
    if "folder" in front:
        folder_id = _folder_id(conn, front.get("folder"))
        if folder_id != row["folder_id"]:
            updates["folder_id"] = folder_id
    if imported:
        duration = front.get("duration_s")
        if isinstance(duration, int) and duration != row["duration_s"]:
            updates["duration_s"] = duration
        summary = front.get("summary_status")
        if summary in SUMMARY_STATUSES and summary != row["summary_status"]:
            updates["summary_status"] = summary
        status = front.get("processing_status")
        if status in FINAL_STATUSES and status != row["processing_status"]:
            updates["processing_status"] = status
    if updates:
        columns = ", ".join(f"{key} = ?" for key in updates)
        conn.execute(f"UPDATE meetings SET {columns} WHERE id = ?",
                     (*updates.values(), meeting_id))
    _apply_attendees(conn, meeting_id, front)


def import_meeting(conn: sqlite3.Connection, vault: Vault, meeting_id: str) -> bool:
    """Add a meeting the other Mac made, from its files, without a commit.
    Returns False when the folder is not ready to import yet (still being
    made, or a meeting.md that does not parse); the next scan tries again."""
    front = _read_front(vault, meeting_id)
    if front is None:
        return False
    has_transcript = vault.transcript_path(meeting_id).is_file()
    status = front.get("processing_status")
    if not has_transcript and status not in FINAL_STATUSES:
        return False  # still recording or processing on the other Mac
    if status not in FINAL_STATUSES:
        status = "ready"
    summary = front.get("summary_status")
    if summary not in SUMMARY_STATUSES:
        summary = "ready" if vault.meeting_md_path(meeting_id).is_file() else "pending"
    title = front.get("title")
    if not isinstance(title, str) or not title.strip():
        title = _title_from_id(meeting_id)
    source = front.get("source") if isinstance(front.get("source"), str) else "online"
    duration = front.get("duration_s") if isinstance(front.get("duration_s"), int) else None
    # One insert, origin included: a meeting must never exist here, even for
    # a moment, as one this Mac made, or this Mac would start processing it.
    conn.execute(
        """INSERT INTO meetings(id, title, folder_id, started_at, duration_s, source,
               vault_path, processing_status, summary_status, created_at, origin)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'imported')""",
        (meeting_id, title.strip(), _folder_id(conn, front.get("folder")),
         _started_at(front, meeting_id, None), duration, source,
         str(vault.meeting_dir(meeting_id)), status, summary, utcnow()),
    )
    _apply_attendees(conn, meeting_id, front)
    _apply_speakers(conn, vault, meeting_id)
    return True


def _to_trash(path: Path, trash: Path) -> bool:
    """Move what is left of a meeting folder to the Trash. True when nothing
    is left in the vault."""
    if not path.exists():
        return True
    try:
        trash.mkdir(parents=True, exist_ok=True)
        target, n = trash / path.name, 2
        while target.exists():
            target = trash / f"{path.name} {n}"
            n += 1
        shutil.move(str(path), str(target))
        return True
    except OSError:
        log.warning("vault scan could not move a deleted meeting to the Trash", exc_info=True)
        return False


# -- the scan --------------------------------------------------------------------

# The start-up scan, the idle timer and a rescan from the app never overlap.
_SCAN_LOCK = threading.Lock()
# Per vault: when each meeting was first seen deleted, and recent removals.
_missing_since: dict[str, dict[str, float]] = {}
_removals: dict[str, list[float]] = {}


def scan_vault(vault: Vault, now: float | None = None,
               trash: Path | None = None) -> ScanResult:
    trash = trash or Path.home() / ".Trash"
    with _SCAN_LOCK:
        conn = open_db(vault.db_path)
        try:
            return _scan(conn, vault, time.time() if now is None else now, trash)
        finally:
            conn.close()


def update_search_index(conn: sqlite3.Connection, vault: Vault, store: Any,
                        embedder: Any, result: ScanResult) -> None:
    """Bring library search in line with a scan: drop removed meetings, index
    imported and updated ones. Search is derived data, so a failure is logged
    and the meeting is indexed again on its next change."""
    if store is None:
        return
    for meeting_id in result.removed:
        try:
            store.delete_meeting(meeting_id)
        except Exception:
            log.warning("vault scan could not remove a meeting from search",
                        extra={"meeting_id": meeting_id})
    if embedder is None:
        return
    from meetingnotes.vectors.indexer import index_meeting

    for meeting_id in result.to_index:
        try:
            index_meeting(conn, vault, store, embedder, meeting_id)
        except Exception:
            log.warning("vault scan could not index a meeting for search",
                        extra={"meeting_id": meeting_id, "stage": "embed"})


def _scan(conn: sqlite3.Connection, vault: Vault, now: float, trash: Path) -> ScanResult:
    result = ScanResult()
    key = str(vault.root)
    missing_since = _missing_since.setdefault(key, {})
    known = {row["id"]: row for row in conn.execute(
        "SELECT id, origin, processing_status, synced_files FROM meetings").fetchall()}

    meetings_dir = vault.meetings_dir
    on_disk = sorted(
        path.name for path in meetings_dir.iterdir()
        if path.is_dir() and not is_sync_artifact(path.name)
    ) if meetings_dir.is_dir() else []

    for meeting_id in on_disk:
        if meeting_id in known:
            continue
        files = snapshot(vault, meeting_id)
        if "meeting.md" not in files and "transcript.md" not in files:
            continue
        if _settling(vault, meeting_id, now):
            continue
        try:
            if import_meeting(conn, vault, meeting_id):
                _store_files(conn, meeting_id, files)
                conn.commit()
                result.imported.append(meeting_id)
        except Exception:
            conn.rollback()
            log.warning("vault scan could not import a meeting folder",
                        extra={"meeting_id": meeting_id}, exc_info=True)

    deleted: list[str] = []
    for meeting_id, row in known.items():
        if row["origin"] == "local" and row["processing_status"] in IN_PROGRESS:
            continue  # this Mac is still recording or processing it
        files = snapshot(vault, meeting_id)
        if row["synced_files"] is None:
            # First look at a meeting this Mac made: remember its files.
            _store_files(conn, meeting_id, files)
            conn.commit()
            continue
        before = json.loads(row["synced_files"])
        if not files and before:
            # No synced file left: deleted on the other Mac, if a later scan
            # still finds it so.
            first = missing_since.setdefault(meeting_id, now)
            if now - first >= CONFIRM_REMOVAL_SECONDS:
                deleted.append(meeting_id)
            continue
        missing_since.pop(meeting_id, None)
        if files == before or _settling(vault, meeting_id, now):
            continue
        imported = row["origin"] == "imported"
        try:
            if before.get("meeting.md") != files.get("meeting.md") and "meeting.md" in files:
                front = _read_front(vault, meeting_id)
                if front is None:
                    continue  # half-written: look again next scan
                _apply_front(conn, meeting_id, front, imported)
            transcript_changed = any(
                before.get(name) != files.get(name) for name in ("transcript.md", "segments.json"))
            if transcript_changed:
                _apply_speakers(conn, vault, meeting_id)
            _store_files(conn, meeting_id, files)
            conn.commit()
            result.updated.append(meeting_id)
        except Exception:
            conn.rollback()
            log.warning("vault scan could not update a meeting",
                        extra={"meeting_id": meeting_id}, exc_info=True)
    for meeting_id in list(missing_since):
        if meeting_id not in known:
            missing_since.pop(meeting_id)

    if deleted:
        recent = [t for t in _removals.get(key, []) if now - t < REMOVAL_WINDOW_SECONDS]
        limit = max(REMOVAL_FLOOR, len(known) // 5)
        if len(recent) + len(deleted) > limit:
            log.warning("vault scan held back %d removals: %d meetings in 24 hours "
                        "would be more than %d", len(deleted), len(recent) + len(deleted), limit)
            result.held = deleted
        else:
            for meeting_id in deleted:
                if not _to_trash(vault.meeting_dir(meeting_id), trash):
                    continue
                conn.execute("DELETE FROM meetings WHERE id = ?", (meeting_id,))
                conn.commit()
                missing_since.pop(meeting_id, None)
                recent.append(now)
                result.removed.append(meeting_id)
        _removals[key] = recent
    if result.imported or result.updated or result.removed:
        log.info("vault scan: %d imported, %d updated, %d removed",
                 len(result.imported), len(result.updated), len(result.removed))
    return result
