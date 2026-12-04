"""This Mac's short name, for new meeting folder names.

Two Macs can share one vault through a sync tool. Each Mac makes meeting
folder names that are unique only among the folders it can see, so the two
could pick the same name for meetings that start in the same minute with the
same title. A short Mac name in every new name keeps them apart."""

from __future__ import annotations

import re
import socket
import subprocess

# Common model words, shortened so a name stays readable in a folder name.
_MODELS = [
    ("macbook-pro", "mbp"),
    ("macbook-air", "mba"),
    ("macbook", "mb"),
    ("mac-studio", "studio"),
    ("mac-mini", "mini"),
    ("mac-pro", "macpro"),
    ("imac", "imac"),
]
MAX_LENGTH = 16


def short_mac_name(host_name: str) -> str:
    """A short, folder-safe name from a host name: 'Jos-MacBook-Pro' gives
    'jos-mbp', 'Jos-Mac-Studio-2' gives 'jos-studio-2'. The whole host name
    is kept, only shortened: macOS keeps local host names unique on the
    network, so two Macs of the same model still get different names."""
    name = re.sub(r"\.local$", "", host_name.strip(), flags=re.IGNORECASE)
    slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
    for model, short in _MODELS:
        slug = re.sub(rf"(^|-){model}(-|$)", rf"\g<1>{short}\g<2>", slug)
    slug = re.sub(r"-+", "-", slug).strip("-")[:MAX_LENGTH].strip("-")
    return slug or "mac"


def local_host_name() -> str:
    try:
        out = subprocess.run(["scutil", "--get", "LocalHostName"],
                             capture_output=True, text=True, timeout=5)
        if out.returncode == 0 and out.stdout.strip():
            return out.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return socket.gethostname().split(".")[0]


def mac_name(configured: str = "") -> str:
    """The configured name, cleaned, or one made from the local host name."""
    if configured.strip():
        slug = re.sub(r"[^a-z0-9]+", "-", configured.lower()).strip("-")[:MAX_LENGTH]
        return slug.strip("-") or "mac"
    return short_mac_name(local_host_name())
