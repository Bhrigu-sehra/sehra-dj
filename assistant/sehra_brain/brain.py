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


class NotReady(Exception):
    """No checked, kept-warm Claude is ready yet."""


class WarmClaude:
    """One long-running `claude -p --input-format stream-json` process.

    Starting Claude Code and Sehra's tools takes a few seconds on the NAS. A warm process has
    already done that, so a question only pays for the model's own answer. Each process is one
    conversation: follow-ups go to the same process, a new conversation takes a fresh one.
    """

    def __init__(self, proc: asyncio.subprocess.Process):
        self.proc = proc
        self.started = time.time()
        self.session_id: str | None = None
        self.mcp_status = "unknown"  # what Claude Code reported for the Sehra tools at the last turn
        self.last_used = time.time()
        self.stderr_tail = b""
        self._err_task = asyncio.create_task(self._drain_stderr())

    async def _drain_stderr(self) -> None:
        assert self.proc.stderr
        while True:
            chunk = await self.proc.stderr.read(4096)
            if not chunk:
                return
            self.stderr_tail = (self.stderr_tail + chunk)[-2000:]

    @property
    def alive(self) -> bool:
        return self.proc.returncode is None

    async def ask(self, prompt: str, timeout: float) -> str:
        assert self.proc.stdin and self.proc.stdout
        msg = {"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": prompt}]}}
        self.proc.stdin.write((json.dumps(msg) + "\n").encode())
        await self.proc.stdin.drain()
        deadline = time.time() + timeout
        while True:
            left = deadline - time.time()
            if left <= 0:
                raise RuntimeError("Claude took too long to answer")
            line = await asyncio.wait_for(self.proc.stdout.readline(), timeout=left)
            if not line:
                raise RuntimeError("Claude Code stopped: " + self.stderr_tail.decode(errors="replace")[-300:])
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            if ev.get("session_id"):
                self.session_id = ev["session_id"]
            if ev.get("type") == "system" and ev.get("subtype") == "init":
                servers = {s.get("name"): s.get("status") for s in ev.get("mcp_servers") or []}
                self.mcp_status = str(servers.get("sehra", "missing"))
            if ev.get("type") == "result":
                self.last_used = time.time()
                if ev.get("is_error"):
                    raise RuntimeError(str(ev.get("result") or "Claude Code failed"))
                return str(ev.get("result") or "").strip()

    def close(self) -> None:
        if self.alive:
            try:
                self.proc.kill()
            except ProcessLookupError:
                pass


class Brain:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        c = cfg["claude"]
        self.command = shutil.which(c["command"]) or os.path.expanduser(c["command"])
        self.model = c["model"]
        self.follow_up = float(c["follow_up_minutes"]) * 60
        self.timeout = float(c["timeout_seconds"])
        self.allow_shell = bool(c["allow_shell"])
        self.allow_web = bool(c.get("allow_web", True))
        self.home = cfg.home_dir
        self.conversations: dict[str, Conversation] = {}
        self.lock = asyncio.Lock()
        # Keep Claude Code running between questions (much faster). Turns itself off if it fails.
        self.warm_enabled = bool(c.get("keep_warm", True))
        self.warm: dict[str, WarmClaude] = {}
        self.spare: WarmClaude | None = None
        self._spare_task: asyncio.Task | None = None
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
        w = self.warm.pop(channel, None)
        if w:
            w.close()

    def _base_cmd(self) -> list[str]:
        allowed = ["mcp__sehra"]
        builtin = []
        if self.allow_shell:
            builtin.append("Bash")
        if self.allow_web:
            builtin += ["WebSearch", "WebFetch"]
        allowed += builtin
        extra = []
        # Lives here rather than in CLAUDE.md so it reaches existing installs too.
        notes = ["Only end a reply with a question when you really need an answer: after a question the "
                 "microphone opens again for the reply. Never end with filler like 'Anything else?'.",
                 "People may speak Hindi or Hinglish, which reaches you in Devanagari. Understand it, but always "
                 "reply in English with Latin letters (Hindi words are fine if written in Latin letters), "
                 "because the voice can only read English. Pass song and artist names to tools in Latin letters."]
        if self.allow_web:
            notes.insert(0, "You are not limited to the house. For general questions (news, prices like gold or "
                            "petrol, weather, sports, facts about people or places) use WebSearch, and WebFetch "
                            "to read a page, then answer in one or two spoken sentences. Never say you can't "
                            "look things up.")
        extra = ["--append-system-prompt", " ".join(notes)]
        return [
            self.command,
            "--model", self.model,
            "--mcp-config", str(self.mcp_config),
            "--strict-mcp-config",
            # Built-in tools: web search (read only) and the shell only if you turned it on.
            "--tools", ",".join(builtin),
            *extra,
            "--allowedTools", *allowed,
        ]

    @staticmethod
    def _env() -> dict:
        # Wait for Sehra's tools to connect before the first turn. Without this, older Claude Code
        # versions start answering before the tools are ready and Claude has nothing to call.
        return {**os.environ, "MCP_CONNECTION_NONBLOCKING": "0", "MCP_CONNECT_TIMEOUT_MS": "20000"}

    async def _start_warm(self) -> WarmClaude:
        cmd = self._base_cmd() + ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                  "--verbose"]
        proc = await asyncio.create_subprocess_exec(
            *cmd, cwd=str(self.home), env=self._env(),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            limit=16 * 1024 * 1024,
        )
        return WarmClaude(proc)

    def close_all(self) -> None:
        for w in list(self.warm.values()) + ([self.spare] if self.spare else []):
            w.close()
        self.warm.clear()
        self.spare = None

    def _home_changed_since(self, t: float) -> bool:
        for f in ("CLAUDE.md", "notes.md"):
            try:
                if (self.home / f).stat().st_mtime > t:
                    return True
            except OSError:
                pass
        return False

    def warm_up(self) -> None:
        """Start a spare Claude in the background so the next new conversation doesn't wait."""
        if not self.warm_enabled or (self.spare and self.spare.alive):
            return
        if self._spare_task and not self._spare_task.done():
            return

        async def go() -> None:
            w = None
            try:
                w = await self._start_warm()
                # One tiny turn so Claude Code finishes starting up and connects the Sehra tools now,
                # not when you ask. Then check the tools really are there.
                for attempt in range(2):
                    await w.ask("[warm-up check, not from a person] Reply with just: OK", self.timeout)
                    if w.mcp_status == "connected":
                        break
                    await asyncio.sleep(3)
                if w.mcp_status != "connected":
                    raise RuntimeError(f"Sehra tools are '{w.mcp_status}' in a kept-warm Claude")
                self.spare = w
            except Exception as e:  # noqa: BLE001
                if w:
                    w.close()
                log.warning("couldn't keep Claude warm (%s), using one process per question", e)
                self.warm_enabled = False

        self._spare_task = asyncio.create_task(go())

    async def _ask_warm(self, channel: str, prompt: str) -> str:
        now = time.time()
        w = self.warm.get(channel)
        if w and (not w.alive or now - w.last_used >= self.follow_up):
            w.close()
            w = None
        if w is None:
            if self._spare_task and not self._spare_task.done():
                await self._spare_task
            w, self.spare = (self.spare, None) if self.spare and self.spare.alive else (None, self.spare)
            if w is not None and self._home_changed_since(w.started):
                w.close()  # it read an older CLAUDE.md or notes.md
                w = None
            if w is None:
                # No checked spare ready: answer this one the reliable way and get a spare going.
                self.warm_up()
                raise NotReady()
            self.warm[channel] = w
            self.warm_up()
        try:
            return await w.ask(prompt, self.timeout)
        except Exception:
            self.warm.pop(channel, None)
            w.close()
            raise

    async def ask(self, text: str, channel: str = "voice", source: str = "voice") -> str:
        """Ask Claude. A follow-up on the same channel within a few minutes continues the conversation."""
        async with self.lock:
            now = time.time()
            conv = self.conversations.get(channel)
            resume = conv.session_id if conv and now - conv.last_used < self.follow_up else None
            stamp = datetime.now().strftime("%A %d %B %Y, %I:%M %p")
            prompt = f"[{stamp} | via {source}]\n{text}"
            started = time.time()
            # A conversation already going the one-off way stays that way, so it keeps its context.
            use_warm = self.warm_enabled and (channel in self.warm or not resume)
            if use_warm:
                try:
                    reply = await self._ask_warm(channel, prompt)
                    if "tools aren't connected" in reply.lower() or "tools aren’t connected" in reply.lower():
                        self.forget(channel)
                        raise RuntimeError("the kept-warm Claude lost its tools")
                    log.info("claude (warm) answered in %.1fs", time.time() - started)
                    return reply
                except NotReady:
                    pass
                except Exception as e:  # noqa: BLE001
                    log.warning("warm Claude failed (%s), falling back to a one-off run", e)
                    self.warm_failures = getattr(self, "warm_failures", 0) + 1
                    if self.warm_failures >= 2:
                        log.warning("turning off keep_warm after repeated failures")
                        self.warm_enabled = False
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
        cmd = self._base_cmd() + ["-p", prompt, "--output-format", "json"]
        if resume:
            cmd += ["--resume", resume]
        started = time.time()
        env = self._env()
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
