"""The Hugging Face token, and the LM Studio API token when LM Studio is set
to require one, live in the macOS Keychain, never in config.json or any file
in the vault. Reads and writes go through the security command;
the runner is injectable so tests prove the target without touching a real
keychain."""

from __future__ import annotations

import subprocess
from typing import Callable

SERVICE = "MeetingNotes"
ACCOUNT = "huggingface-token"
LMSTUDIO_ACCOUNT = "lmstudio-token"

Runner = Callable[..., "subprocess.CompletedProcess[str]"]


class KeychainStore:
    def __init__(self, runner: Runner = subprocess.run, account: str = ACCOUNT):
        self._run = runner
        self._account = account

    def read_token(self) -> str | None:
        result = self._run(
            ["security", "find-generic-password", "-s", SERVICE, "-a", self._account, "-w"],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            return None
        token = result.stdout.strip()
        return token or None

    def write_token(self, token: str) -> None:
        result = self._run(
            ["security", "add-generic-password", "-U",
             "-s", SERVICE, "-a", self._account, "-w", token],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            raise RuntimeError("could not store the token in the Keychain")

    def delete_token(self) -> None:
        self._run(
            ["security", "delete-generic-password", "-s", SERVICE, "-a", self._account],
            capture_output=True, text=True,
        )


def read_hf_token() -> str | None:
    return KeychainStore().read_token()


def lmstudio_token_store() -> KeychainStore:
    return KeychainStore(account=LMSTUDIO_ACCOUNT)
