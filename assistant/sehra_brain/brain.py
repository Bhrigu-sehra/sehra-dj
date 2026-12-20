"""Hands a request to Claude Code in headless mode (`claude -p`) and returns its reply.

Claude runs inside the "home" folder, so it reads CLAUDE.md (who it is, how to talk) and notes.md
(things you asked it to remember). It can only act through the Sehra tools (an MCP server in
tools.py), plus the shell if allow_shell is turned on.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import shutil
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .config import BASE_DIR, Config

log = logging.getLogger("sehra.brain")


@dataclass
class Conversation:
    session_id: str
    last_used: float


class Brain:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        c = cfg["claude"]
        self.command = shutil.which(c["command"]) or os.path.expanduser(c["command"])
        self.model = c["model"]
        self.follow_up = float(c["follow_up_minutes"]) * 60
        self.timeout = float(c["timeout_seconds"])
        self.allow_shell = bool(c["allow_shell"])
        self.home = cfg.home_dir
        self.conversations: dict[str, Conversation] = {}
        self.lock = asyncio.Lock()
        self._prepare_home()
        self.mcp_config = self._write_mcp_config()

    def _prepare_home(self) -> None:
        """Copy the CLAUDE.md template on first run. After that the file is yours to edit."""
        template = BASE_DIR / "home" / "CLAUDE.md"
        target = self.home / "CLAUDE.md"
        if not target.exists() and template.exists():
            shutil.copy(template, target)
        notes = self.home / "notes.md"
        if not notes.exists():
            notes.write_text("# Things to remember\n\n")

    def _write_mcp_config(self) -> Path:
        env = {
            "PYTHONPATH": str(BASE_DIR),
            "SEHRA_CONFIG": str(self.cfg.path) if self.cfg.path else "",
        }
        data = {
            "mcpServers": {
                "sehra": {"command": sys.executable, "args": ["-m", "sehra_brain.tools"], "env": env}
            }
        }
        path = self.cfg.data_dir / "mcp.json"
        path.write_text(json.dumps(data, indent=2))
        return path

    def forget(self, channel: str) -> None:
        self.conversations.pop(channel, None)

    async def ask(self, text: str, channel: str = "voice", source: str = "voice") -> str:
        """Ask Claude. A follow-up on the same channel within a few minutes continues the conversation."""
        async with self.lock:
            now = time.time()
            conv = self.conversations.get(channel)
            resume = conv.session_id if conv and now - conv.last_used < self.follow_up else None
            stamp = datetime.now().strftime("%A %d %B %Y, %I:%M %p")
            prompt = f"[{stamp} | via {source}]\n{text}"
            try:
                reply, session_id = await self._run(prompt, resume)
            except Exception as e:
                if resume:  # the old session may be gone; try once with a fresh one
                    log.warning("resume failed (%s), starting a new conversation", e)
                    reply, session_id = await self._run(prompt, None)
                else:
                    raise
            if session_id:
                self.conversations[channel] = Conversation(session_id, time.time())
            return reply

    async def _run(self, prompt: str, resume: str | None) -> tuple[str, str | None]:
        allowed = ["mcp__sehra"]
        if self.allow_shell:
            allowed.append("Bash")
        cmd = [
            self.command, "-p", prompt,
            "--output-format", "json",
            "--model", self.model,
            "--mcp-config", str(self.mcp_config),
            "--strict-mcp-config",
            # Built-in tools: none, or only the shell if you turned it on.
            "--tools", "Bash" if self.allow_shell else "",
            "--allowedTools", *allowed,
        ]
        if resume:
            cmd += ["--resume", resume]
        started = time.time()
        # Wait for Sehra's tools to connect before the first turn. Without this, older Claude Code
        # versions start answering before the tools are ready and Claude has nothing to call.
        env = {**os.environ, "MCP_CONNECTION_NONBLOCKING": "0", "MCP_CONNECT_TIMEOUT_MS": "20000"}
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            cwd=str(self.home),
            env=env,
            stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            out, err = await asyncio.wait_for(proc.communicate(), timeout=self.timeout)
        except asyncio.TimeoutError:
            proc.kill()
            raise RuntimeError("Claude took too long to answer")
        log.info("claude finished in %.1fs (exit %s)", time.time() - started, proc.returncode)
        try:
            data = json.loads(out.decode() or "{}")
        except json.JSONDecodeError:
            raise RuntimeError(f"Claude Code gave no answer: {err.decode()[-400:] or out.decode()[-400:]}")
        if isinstance(data, list):  # some versions print a list of events
            data = next((d for d in reversed(data) if d.get("type") == "result"), {})
        if data.get("is_error") or proc.returncode != 0:
            raise RuntimeError(str(data.get("result") or err.decode()[-400:] or "Claude Code failed"))
        return str(data.get("result") or "").strip(), data.get("session_id")
