"""Remove junk meetings left by failed recording starts.

A recording whose audio tap failed to start used to be handed to the backend
as an empty WAV, which produced a meeting with a 0-byte audio file and no
transcript. The app no longer creates these, and this sweep clears any that a
previous version left behind. It runs once at backend startup and only ever
removes meetings that captured nothing and hold no text: never one imported
from the other Mac of a shared vault, which has no audio by design.
"""

from __future__ import annotations

import shutil
import sqlite3

from meetingnotes.storage.vault import Vault


def purge_empty_recordings(conn: sqlite3.Connection, vault: Vault) -> list[str]:
    """Delete meetings whose audio file is empty or missing and that never
    produced a transcript. Returns the meeting ids removed."""
    from meetingnotes.jobs.importer import has_notes
    from meetingnotes.storage.vault_sync import has_text

    removed: list[str] = []
    for row in conn.execute(
            "SELECT id, processing_status, origin FROM meetings").fetchall():
        meeting_id = row["id"]
        audio = vault.audio_path(meeting_id)
        transcript = vault.transcript_path(meeting_id)
        # 44 bytes is a header with no samples; at or below that it captured
        # nothing.
        audio_empty = (not audio.exists()) or audio.stat().st_size <= 44
        # A placeholder for a recording in progress has no audio yet, and one
        # whose recording failed is kept for the notes written into it.
        if row["processing_status"] == "recording" or has_notes(vault, meeting_id):
            continue
        # A meeting from the other Mac of a shared vault has no audio here by
        # design, and a folder with text in it is never junk. A delete here
        # would also sync to the other Mac.
        if row["origin"] == "imported" or has_text(vault, meeting_id):
            continue
        if audio_empty and not transcript.exists():
            conn.execute("DELETE FROM meetings WHERE id = ?", (meeting_id,))
            shutil.rmtree(vault.meeting_dir(meeting_id), ignore_errors=True)
            removed.append(meeting_id)
    if removed:
        conn.commit()
    return removed
