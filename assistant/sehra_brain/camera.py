"""Small client for the Sehra Cam phone API (port 8080 on the phone)."""
from __future__ import annotations

import json
import urllib.parse
import urllib.request


class Camera:
    def __init__(self, url: str, api_key: str):
        self.url = url.rstrip("/")
        self.key = api_key

    def _req(self, method: str, path: str, params: dict | None = None, timeout: float = 6) -> dict:
        if not self.url:
            raise RuntimeError("The camera address isn't set. Add [camera] url to Sehra's config.toml.")
        q = f"?{urllib.parse.urlencode(params)}" if params else ""
        req = urllib.request.Request(f"{self.url}{path}{q}", method=method, data=b"" if method == "POST" else None)
        if self.key:
            req.add_header("X-Api-Key", self.key)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read().decode() or "{}"
        try:
            return json.loads(body)
        except json.JSONDecodeError:
            return {"text": body}

    def summary(self) -> str:
        return str(self._req("GET", "/api/summary").get("text", "No answer from the camera."))

    def status(self) -> dict:
        return self._req("GET", "/api/status")

    def action(self, do: str, **params) -> dict:
        return self._req("POST", "/api/action", {"do": do, **{k: v for k, v in params.items() if v is not None}})
