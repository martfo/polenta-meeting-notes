"""config.json schema and load/save.

The Hugging Face token never appears here. It lives in the macOS Keychain
(see meetingnotes.storage.keychain).
"""

from __future__ import annotations

import json
from pathlib import Path

from pydantic import BaseModel


class Config(BaseModel):
    # Unknown keys are ignored, so an older config.json still loads. (Audio
    # retention used to sit here as audio_retention_days; it was never
    # applied, and now lives in the settings table, chosen in the app.)
    vault_path: str
    backend_port: int = 8765
    lmstudio_base_url: str = "http://127.0.0.1:1234/v1"
    # The LM Studio model id for summaries and chat, for example
    # "publisher/model-name". Empty: the first loaded chat model.
    lmstudio_model: str = ""
    embedding_model: str = "bge-m3"
    language: str = "en"
    owner_name: str = "Me"
    match_threshold: float = 0.75
    veto_margin: float = 0.10
    ocr_enabled: bool = True
    silence_rms_threshold: float = 0.006
    # Domain vocabulary (product names, jargon, acronyms) fed to Whisper as an
    # initial prompt alongside the meeting's participant names, so it biases
    # towards them instead of guessing a common-word homophone.
    glossary: list[str] = []
    log_level: str = "info"
    # This Mac's short name in new meeting folder names, for a vault shared by
    # two Macs. Empty: made from the Mac's local host name.
    mac_name: str = ""


def default_config(vault_path: Path | str) -> Config:
    return Config(vault_path=str(vault_path))


def load_config(path: Path) -> Config:
    return Config.model_validate(json.loads(path.read_text()))


def save_config(config: Config, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(config.model_dump(), indent=2) + "\n")
