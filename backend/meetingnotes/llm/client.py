"""The LM Studio client, OpenAI-compatible, on 127.0.0.1:1234.

No model name is hardcoded. With one model loaded LM Studio serves it
whatever the name field says, but with two or more loaded it refuses a
request that names none. So each chat names a loaded chat model: the one
set as lmstudio_model in config.json, else the first loaded LLM. To find the
loaded models, read /api/v0/models and filter for state == "loaded";
/v1/models is wrong for this because it lists every downloaded model.

A request LM Studio refuses for any other reason raises LMStudioRequestFailed
with LM Studio's own error text, so the app can say why.

When LM Studio is set to require authentication, every request carries its
API token as a bearer token. The token lives in the Keychain; the backend
loads it at startup and the app replaces it through /lmstudio/token. A
refused token shows as the status "token_rejected", and the summary waits,
as it does when LM Studio is down.
"""

from __future__ import annotations

from typing import Any

import httpx

from meetingnotes.llm.errors import (
    LMStudioRequestFailed,
    LMStudioTokenRejected,
    LMStudioUnavailable,
)

DEFAULT_BASE_URL = "http://127.0.0.1:1234/v1"


class LMStudioClient:
    def __init__(self, base_url: str = DEFAULT_BASE_URL, http: httpx.Client | None = None,
                 timeout_s: float = 600.0, token: str | None = None,
                 model: str | None = None):
        self.base_url = base_url.rstrip("/")
        # A fixed model id from config.json; None picks a loaded one.
        self.model = model or None
        self._http = http or httpx.Client(timeout=timeout_s)
        self._token = token or None

    @property
    def has_token(self) -> bool:
        return self._token is not None

    def set_token(self, token: str | None) -> None:
        """Use this token from the next request on; None or "" sends none."""
        self._token = (token or "").strip() or None

    def _headers(self) -> dict[str, str]:
        return {"Authorization": f"Bearer {self._token}"} if self._token else {}

    @staticmethod
    def _check_auth(response: httpx.Response) -> None:
        if response.status_code in (401, 403):
            raise LMStudioTokenRejected(
                "LM Studio refused the request: it needs a valid API token")

    @property
    def _server_root(self) -> str:
        # http://127.0.0.1:1234/v1 -> http://127.0.0.1:1234
        return self.base_url.removesuffix("/v1")

    def chat(self, messages: list[dict[str, str]], temperature: float = 0.2) -> str:
        payload: dict[str, Any] = {"messages": messages, "temperature": temperature}
        model = self.chat_model()
        if model:
            payload["model"] = model
        try:
            response = self._http.post(f"{self.base_url}/chat/completions", json=payload,
                                       headers=self._headers())
        except httpx.TransportError as exc:
            raise LMStudioUnavailable(f"LM Studio is not reachable: {exc}") from exc
        self._check_auth(response)
        if response.status_code >= 500:
            raise LMStudioUnavailable(f"LM Studio returned {response.status_code}")
        if response.status_code >= 400:
            raise LMStudioRequestFailed(
                f"LM Studio refused the request ({response.status_code}): "
                f"{_error_text(response)}")
        return response.json()["choices"][0]["message"]["content"]

    def chat_model(self) -> str | None:
        """The model to name in a chat request: the configured one, else the
        first loaded LLM (an embedding model cannot chat). None when the
        loaded models cannot be read; LM Studio then picks, as before."""
        if self.model:
            return self.model
        try:
            loaded = self.loaded_models()
        except LMStudioTokenRejected:
            raise
        except LMStudioUnavailable:
            return None
        chat_models = [m for m in loaded if m.get("type") != "embeddings"]
        return chat_models[0]["id"] if chat_models else None

    def loaded_models(self) -> list[dict[str, Any]]:
        try:
            response = self._http.get(f"{self._server_root}/api/v0/models",
                                      headers=self._headers())
            self._check_auth(response)
            response.raise_for_status()
        except httpx.HTTPError as exc:
            raise LMStudioUnavailable(f"LM Studio is not reachable: {exc}") from exc
        models = response.json().get("data", [])
        return [m for m in models if m.get("state") == "loaded"]

    def status(self) -> str:
        """One of: unreachable, token_rejected, no_model_loaded, ready. Drives
        the first-run guidance and the summary-pending state."""
        try:
            loaded = self.loaded_models()
        except LMStudioTokenRejected:
            return "token_rejected"
        except LMStudioUnavailable:
            return "unreachable"
        return "ready" if loaded else "no_model_loaded"


def _error_text(response: httpx.Response) -> str:
    """LM Studio's own reason, from {"error": "..."} or {"error": {"message":
    "..."}}; the raw body, cut short, if it is neither."""
    try:
        error = response.json().get("error")
    except ValueError:
        error = None
    if isinstance(error, dict):
        error = error.get("message")
    return str(error or response.text)[:300]
