"""The Sehra service: WebSocket for phones, a small HTTP API, timers, and a test page.

  ws  /stream?token=..&device=..      phone mic in, beeps and spoken replies out (protocol in README)
  POST /api/ask      {"text", "channel"?, "speak_on"?}   ask Sehra, get {"text"} back
  POST /api/say      {"text", "device"?}                 make the phone(s) say something
  GET  /api/tts?text=...                                 a WAV of any text (used by the test page)
  POST /api/reminders {"in_seconds", "text"}             set a reminder (used by Claude's tools)
  GET  /api/health                                       what's connected and what it's doing
  GET  /api/history?after=<id>                           conversation log + each phone's state
  GET  /                                                  test page (type or talk from a browser)
"""
from __future__ import annotations

import argparse
import asyncio
import collections
import hmac
import json
import logging
import os
import re
import time
from datetime import datetime
from typing import Callable
from dataclasses import dataclass, field
from pathlib import Path

from aiohttp import WSMsgType, web

from . import config as config_mod
from .brain import Brain
from .music import Music
from .listener import VoiceSession
from .stt import Transcriber
from .tts import Speaker, wav_seconds
from .clips import ClipStore

log = logging.getLogger("sehra")
STATIC = Path(__file__).parent / "static"


@dataclass
class Client:
    name: str
    ws: web.WebSocketResponse
    session: VoiceSession
    phase: str = "idle"
    send_lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    on_phase: Callable[[str, str], None] | None = None

    def set_phase(self, phase: str) -> None:
        if phase != self.phase:
            self.phase = phase
            if self.on_phase:
                self.on_phase(self.name, phase)

    async def send_json(self, data: dict) -> None:
        if self.ws.closed:
            return
        async with self.send_lock:
            await self.ws.send_str(json.dumps(data))

    async def send_reply(self, text: str, wav: bytes) -> None:
        if self.ws.closed:
            return
        self.set_phase("speaking")
        async with self.send_lock:  # reply text and its audio must arrive back to back
            await self.ws.send_str(json.dumps({"type": "reply", "text": text}))
            await self.ws.send_bytes(wav)


_TIME_Q = re.compile(r"^(what('s| is)? (the )?time( is it)?( now)?|what time is it( now)?|time (kya|kitna) (hua|hai)( hai)?|kitne baje( hai)?( hain)?|kya time (hua|hai)( hai)?|tell me the time)$")
_DATE_Q = re.compile(r"^(what('s| is)? (the |today's )?date( today)?|what day is (it )?(today)?|aaj (kya|kaun sa) (din|date|tarikh) hai)$")


_RECORD_Q = re.compile(r"\b(record|train|learn)\b.*\b(wake ?word|my voice|name)\b")
_STOP_Q = re.compile(r"^(no |okay |ok )?(stop|cancel|never ?mind|nothing|no thanks|no thank you|thats all|that is all|"
                     r"leave it|forget it|bas|bas karo|rehne do|chhodo|kuch nahi|koi baat nahi)( please| now| thanks| thank you)?$")
_MUTE_Q = re.compile(r"^(please )?(stop listening|mute( yourself| the mic| microphone)?|go to sleep|dont listen|do not listen)( please| now)?$")


def quick_answer(text: str) -> str | None:
    """Answer the time and date questions right away, without a trip to Claude."""
    q = re.sub(r"[^a-z' ]", "", text.lower()).strip()
    q = re.sub(r"^(please |so |okay |ok |and )+|( please)$", "", q).strip()
    now = datetime.now()
    if _TIME_Q.match(q):
        return "It's " + now.strftime("%I:%M %p").lstrip("0") + "."
    if _DATE_Q.match(q):
        return "It's " + now.strftime("%A, %d %B").replace(" 0", " ") + "."
    return None


class Sehra:
    def __init__(self, cfg: config_mod.Config):
        self.cfg = cfg
        self.token = str(cfg["server"]["token"])
        self.clients: dict[str, Client] = {}
        w, s, t = cfg["wake"], cfg["stt"], cfg["tts"]
        self.command_stt = Transcriber(s["model"], s["language"], int(s["threads"]), s["initial_prompt"])
        self.wake_stt = None
        self.wake_engine = w["engine"]
        self.oww_model = ""
        if self.wake_engine == "openwakeword":
            self.oww_model = self._prepare_oww(str(w.get("openwakeword_model") or "hey_jarvis"))
            if not self.oww_model:
                log.error("openWakeWord isn't working, falling back to the Whisper wake word")
                self.wake_engine = "whisper"
        if self.wake_engine == "whisper":
            if w["whisper_model"] == s["model"]:
                self.wake_stt = self.command_stt
            else:
                self.wake_stt = Transcriber(w["whisper_model"], s["language"], int(s["threads"]), s["initial_prompt"])
        self.speaker = Speaker(t["voice"], cfg.path_of("tts", "voices_dir"), float(t["speed"]),
                               int(t["speaker"]) if int(t.get("speaker", -1)) >= 0 else None)
        self.brain = Brain(cfg)
        j = cfg["jellyfin"]
        self.music = Music(j["url"], j["api_key"], timeout=2.0)
        self.pause_on_wake = bool(j.get("pause_on_wake", True)) and self.music.ready
        self.ducked: dict[str, dict[str, str]] = {}   # device -> {session id: song id} we paused
        self.last_command: dict[str, str] = {}
        self.asked_back: set[str] = set()   # devices whose last reply ended with a question
        self.turn: dict[str, int] = {}       # bumped by "stop": replies from older turns are dropped
        self.listen_after_question = bool(cfg["wake"].get("listen_after_question", True))
        self.history: collections.deque[dict] = collections.deque(maxlen=200)
        self.history_seq = 0
        self.listeners: set[asyncio.Queue] = set()
        self.clips = ClipStore(cfg.data_dir / "wake_clips", bool(w.get("save_clips", True)),
                               int(w.get("clips_max", 500)))
        self.pending_record: dict[str, float] = {}  # device -> seconds to record once the prompt has played
        self.mute_file = cfg.data_dir / "muted"
        self.muted = self.mute_file.exists()  # survives restarts
        self.reminders_file = cfg.data_dir / "reminders.json"
        self.reminders: list[dict] = self._load_reminders()
        self.next_reminder_id = max([r["id"] for r in self.reminders], default=0) + 1

    # ---------- auth ----------
    def authorised(self, request: web.Request) -> bool:
        if not self.token:
            return True
        auth = request.headers.get("Authorization", "")
        bearer = auth[7:].strip() if auth.lower().startswith("bearer ") else ""
        given = request.headers.get("X-Token") or bearer or request.query.get("token") or ""
        return hmac.compare_digest(given, self.token)

    @web.middleware
    async def cors_mw(self, request: web.Request, handler):
        """The camera dashboard is served by the phone, so its Sehra tab calls this API from another origin."""
        if request.method == "OPTIONS" and request.path.startswith("/api"):
            resp: web.StreamResponse = web.Response(status=204)
        else:
            try:
                resp = await handler(request)
            except web.HTTPException as e:
                resp = e
        if request.path.startswith("/api"):
            resp.headers["Access-Control-Allow-Origin"] = request.headers.get("Origin", "*")
            resp.headers["Access-Control-Allow-Headers"] = "Authorization, Content-Type, X-Token"
            resp.headers["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS"
            resp.headers["Access-Control-Max-Age"] = "600"
            resp.headers["Vary"] = "Origin"
        return resp

    @web.middleware
    async def auth_mw(self, request: web.Request, handler):
        if (request.path.startswith("/api") or request.path == "/stream") and request.path != "/api/ping":
            if not self.authorised(request):
                return web.json_response({"error": "wrong or missing token"}, status=401)
        return await handler(request)

    # ---------- conversation history (shown in the camera dashboard's Sehra tab) ----------
    def log_event(self, kind: str, text: str, source: str) -> int:
        """kind: heard (what you said), reply (what Sehra said), error, wake. Returns the entry id."""
        self.history_seq += 1
        role = {"heard": "user", "reply": "sehra", "error": "error", "wake": "wake"}.get(kind, kind)
        via = "voice" if source in self.clients or source.startswith("voice") else "typed"
        if source in ("reminder", "announcement"):
            via = source
        self.history.append({
            "id": self.history_seq,
            "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "role": role, "text": text, "source": via, "device": source,
        })
        if role != "wake":
            self.broadcast("item", self.history[-1])
        return self.history_seq

    # ---------- live events for the dashboard (Server-Sent Events) ----------
    def broadcast(self, event: str, data: dict) -> None:
        for q in list(self.listeners):
            try:
                q.put_nowait((event, data))
            except asyncio.QueueFull:
                pass  # a stuck browser tab shouldn't hold anything up

    def phase_changed(self, device: str, phase: str) -> None:
        self.broadcast("state", {"device": device, "phase": phase, "state": self.phase()})
        if self.pause_on_wake:
            if phase == "listening" and device not in self.ducked:
                self.ducked[device] = {}
                asyncio.create_task(self._duck(device))
            elif phase == "idle" and device in self.ducked:
                asyncio.create_task(self._unduck(device))

    # ---------- music pauses while you talk to Sehra ----------
    async def _duck(self, device: str) -> None:
        loop = asyncio.get_running_loop()
        try:
            players = await loop.run_in_executor(None, self.music.players)
            playing = {s["Id"]: (s.get("NowPlayingItem") or {}).get("Id", "") for s in players
                       if s.get("NowPlayingItem") and not (s.get("PlayState") or {}).get("IsPaused")}
            if playing:
                await loop.run_in_executor(None, self.music.resume_or_pause, list(playing), "Pause")
                log.info("paused music on %d player(s) while listening", len(playing))
            if device in self.ducked:
                self.ducked[device] = playing
        except Exception as e:  # noqa: BLE001
            log.warning("couldn't pause music: %s", e)

    async def _unduck(self, device: str) -> None:
        await asyncio.sleep(0.5)
        paused = self.ducked.pop(device, None) or {}
        said = self.last_command.pop(device, "").lower()
        if not paused:
            return
        # You asked to pause or stop it: leave it paused. Anything else (a question, the lights,
        # "volume up") gets the song back. "Next song" or "play X" already started something new,
        # which the song check below notices.
        if re.search(r"\b(pause|stop|band|mute|chup|quiet|shut)\b", said):
            log.info("music stays paused: you said %r", said)
            return
        loop = asyncio.get_running_loop()
        try:
            players = {s["Id"]: s for s in await loop.run_in_executor(None, self.music.players)}
            still, moved = [], 0
            for sid, song in paused.items():
                p = players.get(sid)
                if not p:
                    continue
                now = (p.get("NowPlayingItem") or {}).get("Id", "")
                if now and song and now != song:
                    moved += 1  # a new song was started meanwhile
                    continue
                still.append(sid)  # Unpause is harmless if it's already playing
            if still:
                await loop.run_in_executor(None, self.music.resume_or_pause, still, "Unpause")
                log.info("resumed music on %d player(s)", len(still))
            else:
                log.info("music not resumed: %s", "a new song is playing" if moved else "player closed")
        except Exception as e:  # noqa: BLE001
            log.warning("couldn't resume music: %s", e)

    async def api_events(self, request: web.Request) -> web.StreamResponse:
        """GET /api/events?token=..  A live stream: `state` the moment Sehra wakes, thinks, speaks or
        goes idle, and `item` for each new line of the conversation. Use EventSource in a browser."""
        resp = web.StreamResponse(headers={
            "Content-Type": "text/event-stream",
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
            # Set here: headers go out at prepare(), before the CORS middleware sees the response.
            "Access-Control-Allow-Origin": request.headers.get("Origin", "*"),
            "Vary": "Origin",
        })
        await resp.prepare(request)
        q: asyncio.Queue = asyncio.Queue(maxsize=100)
        self.listeners.add(q)
        try:
            hello = {"state": self.phase(), "muted": self.muted,
                     "devices": {n: c.phase for n, c in self.clients.items()},
                     "last_id": self.history_seq}
            await resp.write(f"event: hello\ndata: {json.dumps(hello)}\n\n".encode())
            while True:
                try:
                    event, data = await asyncio.wait_for(q.get(), timeout=15)
                    if event == "bye":
                        break
                    await resp.write(f"event: {event}\ndata: {json.dumps(data)}\n\n".encode())
                except asyncio.TimeoutError:
                    await resp.write(b": keep-alive\n\n")
        except (ConnectionResetError, asyncio.CancelledError, RuntimeError):
            pass
        finally:
            self.listeners.discard(q)
        return resp

    def phase(self) -> str:
        """idle | listening | thinking | speaking, for the first connected phone (or idle)."""
        for c in self.clients.values():
            return c.phase
        return "idle"

    # ---------- speaking ----------
    async def tts(self, text: str) -> bytes:
        return await asyncio.get_running_loop().run_in_executor(None, self.speaker.wav, text)

    async def speak(self, client: Client, text: str) -> None:
        t = time.time()
        wav = await self.tts(text)
        log.info("speech made in %.1fs", time.time() - t)
        client.session.set_busy(wav_seconds(wav) + 15)
        await client.send_reply(text, wav)

    async def speak_on(self, target: str | None, text: str) -> list[str]:
        targets = list(self.clients.values()) if not target or target == "all" else (
            [self.clients[target]] if target in self.clients else [])
        if not targets:
            return []
        wav = await self.tts(text)
        for c in targets:
            c.session.set_busy(wav_seconds(wav) + 15)
            try:
                await c.send_reply(text, wav)
            except Exception:
                log.exception("couldn't send to %s", c.name)
        return [c.name for c in targets]

    # ---------- voice commands ----------
    async def handle_command(self, session: VoiceSession, text: str) -> None:
        client = self.clients.get(session.name)
        self.log_event("heard", text, session.name)
        self.last_command[session.name] = text
        turn = self.turn.get(session.name, 0)
        if _STOP_Q.match(re.sub(r"[^a-z ]", "", text.lower()).strip()):
            log.info("[%s] you said stop: ending the conversation", session.name)
            await self.stop_conversation(session.name, "voice")
            return
        if self.wake_engine == "openwakeword" and _RECORD_Q.search(text.lower()):
            self.pending_record[session.name] = 60
            if client and not client.ws.closed:
                await self.speak(client, "Okay. After this, for one minute, say the wake word again and again, "
                                         "with a short pause each time. Try near and far, loud and soft.")
            return
        if _MUTE_Q.match(re.sub(r"[^a-z ]", "", text.lower()).strip()):
            await self.set_muted(True, f"voice, {session.name}")
            quick = "Okay, I've stopped listening. Unmute me from the dashboard."
        else:
            quick = quick_answer(text)
        if quick:
            log.info("answered locally, no Claude needed")
            self.log_event("reply", quick, session.name)
            if client and not client.ws.closed:
                await self.speak(client, quick)
            return
        try:
            reply = await self.brain.ask(text, channel=f"voice:{session.name}", source=f"voice, {session.name}")
        except Exception as e:
            log.exception("brain failed")
            self.log_event("error", str(e)[:300], session.name)
            reply = f"Sorry, something went wrong. {str(e)[:120]}"
            if client:
                await client.send_json({"type": "error", "text": str(e)[:300]})
        if self.turn.get(session.name, 0) != turn:
            log.info("[%s] dropped a reply: the conversation was stopped meanwhile", session.name)
            return
        if not reply:
            reply = "Done."
        self.log_event("reply", reply, session.name)
        if self.listen_after_question and reply.rstrip().rstrip('"\'').endswith("?"):
            self.asked_back.add(session.name)
        if client and not client.ws.closed:
            await self.speak(client, reply)

    def _make_session(self, name: str, ws_client_box: dict, push_to_talk: bool) -> VoiceSession:
        async def on_event(ev: dict) -> None:
            if ev.get("type") == "wake":
                self.log_event("wake", "", name)
            if ev.get("type") == "recorded":
                n = int(ev.get("count") or 0)
                total = self.clips.counts()["mine"]
                log.info("[%s] recording done: %d new clips (%d in all)", name, n, total)
                c = ws_client_box.get("client")
                if c and not c.ws.closed:
                    asyncio.create_task(self.speak(c, f"Done. I saved {n} clips of your voice, {total} in all."))
                return
            c = ws_client_box.get("client")
            if c and ev.get("type") in ("wake", "thinking", "idle"):
                c.set_phase({"wake": "listening", "thinking": "thinking", "idle": "idle"}[ev["type"]])
            if c:
                await c.send_json(ev)

        async def on_command(session: VoiceSession, text: str) -> None:
            c = ws_client_box.get("client")
            if c:
                await c.send_json({"type": "heard", "text": text})
            asyncio.create_task(self.handle_command(session, text))

        w = self.cfg["wake"]
        oww = None
        words = list(w["words"])
        if self.wake_engine == "openwakeword":
            words = []  # "Sehra" is just a name now, not something to cut out of what you say
            from openwakeword.model import Model  # optional dependency

            oww = Model(wakeword_models=[self.oww_model], inference_framework="onnx")
            # "hey_jarvis" -> also strip "jarvis" if it ends up in the command text
            words += [p for p in re.split(r"[_\W]+", os.path.basename(self.oww_model).split("_v0")[0].lower())
                      if p and p not in ("hey", "hi", "ok", "onnx")]
        return VoiceSession(
            name,
            wake_engine=self.wake_engine,
            wake_words=words,
            vad_level=int(w["vad_level"]),
            wake_stt=self.wake_stt,
            command_stt=self.command_stt,
            oww=oww,
            oww_threshold=float(w["openwakeword_threshold"]),
            oww_patience=int(w.get("openwakeword_patience", 2)),
            on_event=on_event,
            on_command=on_command,
            push_to_talk=push_to_talk,
            beam_size=int(self.cfg["stt"].get("beam_size", 1)),
            on_clip=lambda kind, pcm, score: self.clips.save(kind, pcm, name, score),
        )

    @staticmethod
    def _prepare_oww(model: str) -> str:
        """A path to an .onnx file, or a built-in name like "hey_jarvis" (downloaded on first use).
        Returns what to pass to openwakeword's Model, or "" if it can't be used."""
        try:
            import openwakeword
            from openwakeword import utils
            from openwakeword.model import Model
        except Exception as e:  # noqa: BLE001
            log.error("openwakeword isn't installed (%s). Run: .venv/bin/pip install --no-deps openwakeword", e)
            return ""
        try:
            if model.endswith(".onnx") or "/" in model:
                path = os.path.expanduser(model)
                if not os.path.exists(path):
                    log.error("wake word model not found: %s", path)
                    return ""
                utils.download_models([])  # the shared feature models only
            else:
                if model not in openwakeword.MODELS:
                    log.error("unknown built-in wake word %r, pick one of %s", model, ", ".join(openwakeword.MODELS))
                    return ""
                utils.download_models([model])
                path = model
            Model(wakeword_models=[path], inference_framework="onnx")  # load once to fail early
            log.info("Wake word: openWakeWord %s", model)
            return path
        except Exception:
            log.exception("couldn't load the openWakeWord model %r", model)
            return ""

    async def ws_stream(self, request: web.Request) -> web.StreamResponse:
        ws = web.WebSocketResponse(heartbeat=30, max_msg_size=8 * 1024 * 1024)
        await ws.prepare(request)
        name = request.query.get("device") or request.remote or "phone"
        box: dict = {}
        session = self._make_session(name, box, push_to_talk=request.query.get("ptt") == "1")
        client = Client(name, ws, session, on_phase=self.phase_changed)
        box["client"] = client
        old = self.clients.get(name)
        self.clients[name] = client
        if old and not old.ws.closed:
            await old.ws.close()
        log.info("%s connected from %s", name, request.remote)
        if self.muted:
            await client.send_json({"type": "mute", "on": True})
        pinger = asyncio.create_task(self._ping(client))
        try:
            async for msg in ws:
                if msg.type == WSMsgType.BINARY:
                    if not self.muted:  # muted: the audio is thrown away unheard
                        await session.feed(msg.data)
                elif msg.type == WSMsgType.TEXT:
                    try:
                        data = json.loads(msg.data)
                    except json.JSONDecodeError:
                        continue
                    kind = data.get("type")
                    if kind == "played":
                        session.done_speaking()
                        if name in self.pending_record:
                            session.start_recording(self.pending_record.pop(name))
                            log.info("[%s] recording wake word clips", name)
                            client.set_phase("idle")
                        elif name in self.asked_back and not self.muted and not session.push_to_talk:
                            # Sehra asked you something: listen for the answer without "Hey Jarvis".
                            self.asked_back.discard(name)
                            log.info("[%s] reply was a question, listening for the answer", name)
                            await session.start_listening(keep_audio=False)
                        else:
                            self.asked_back.discard(name)
                            client.set_phase("idle")
                    elif kind == "hello":
                        log.info("%s says hello: %s", name, {k: v for k, v in data.items() if k != "type"})
                    elif kind in ("stop", "cancel"):
                        # The phone's power button (or any "stop" press): end this conversation now.
                        await self.stop_conversation(name, data.get("by") or "phone button")
                    elif kind == "ptt":
                        if data.get("on"):
                            await session.push_to_talk_start()
                        elif session.state == "listening":
                            await session.finish()
                elif msg.type == WSMsgType.ERROR:
                    break
        finally:
            pinger.cancel()
            if self.clients.get(name) is client:
                del self.clients[name]
            log.info("%s disconnected", name)
        return ws

    async def _ping(self, client: Client) -> None:
        while True:
            await asyncio.sleep(20)
            try:
                await client.send_json({"type": "ping"})
            except Exception:
                return

    # ---------- HTTP API ----------
    async def api_ask(self, request: web.Request) -> web.Response:
        body = await request.json()
        text = str(body.get("text") or "").strip()
        if not text:
            return web.json_response({"error": "text is empty"}, status=400)
        channel = str(body.get("channel") or "api")
        source = str(body.get("source") or "typed")
        self.log_event("heard", text, source)
        try:
            reply = await self.brain.ask(text, channel=channel, source=source)
        except Exception as e:
            log.exception("brain failed")
            self.log_event("error", str(e)[:300], source)
            return web.json_response({"error": str(e)}, status=500)
        rid = self.log_event("reply", reply, source)
        spoken = []
        target = body.get("speak_on") or ("all" if body.get("speak") else None)
        if target:
            spoken = await self.speak_on(str(target), reply)
        return web.json_response({"text": reply, "reply": reply, "id": rid, "spoken_on": spoken})

    async def api_say(self, request: web.Request) -> web.Response:
        body = await request.json()
        text = str(body.get("text") or "").strip()
        if not text:
            return web.json_response({"error": "text is empty"}, status=400)
        devices = await self.speak_on(body.get("device"), text)
        self.log_event("reply", text, "announcement")
        return web.json_response({"ok": bool(devices), "devices": devices})

    async def api_tts(self, request: web.Request) -> web.Response:
        text = request.query.get("text", "").strip()[:2000]
        wav = await self.tts(text or "Hello, I'm Sehra.")
        return web.Response(body=wav, content_type="audio/wav")

    async def api_health(self, request: web.Request) -> web.Response:
        return web.json_response({
            "ok": True,
            "devices": {n: c.session.state for n, c in self.clients.items()},
            "wake_engine": self.wake_engine,
            "model": self.cfg["claude"]["model"],
            "reminders": len(self.reminders),
            "muted": self.muted,
        })

    async def set_muted(self, on: bool, by: str) -> None:
        on = bool(on)
        if on == self.muted:
            return
        self.muted = on
        if on:
            self.mute_file.write_text(time.strftime("%Y-%m-%d %H:%M:%S") + f" by {by}\n")
        else:
            self.mute_file.unlink(missing_ok=True)
        log.info("microphone %s (%s)", "muted" if on else "unmuted", by)
        for c in list(self.clients.values()):
            if on and c.session.state == "listening":
                c.session.state = "idle"
                c.session._reset()
                c.set_phase("idle")
            # The phone app can use this to stop sending audio at all and show a muted icon.
            await c.send_json({"type": "mute", "on": on})
        self.broadcast("mute", {"muted": on})

    async def stop_conversation(self, device: str, by: str = "") -> None:
        """Stop listening, stop talking, forget the follow-up and go back to waiting for the wake word."""
        self.turn[device] = self.turn.get(device, 0) + 1
        self.asked_back.discard(device)
        self.brain.forget(f"voice:{device}")
        c = self.clients.get(device)
        log.info("[%s] conversation stopped (%s)", device, by)
        self.log_event("stop", by, device)
        if not c:
            return
        c.session.state = "busy"   # done_speaking() then clears everything back to idle
        c.session.done_speaking()
        await c.send_json({"type": "stop"})  # the phone stops any reply that is playing
        c.set_phase("idle")

    async def api_stop(self, request: web.Request) -> web.Response:
        """POST {"device": name} (or none for every device): end the conversation, like the power button."""
        body = await request.json() if request.can_read_body else {}
        devices = [body["device"]] if body.get("device") else list(self.clients)
        for d in devices:
            await self.stop_conversation(str(d), "dashboard")
        return web.json_response({"ok": True, "stopped": devices})

    async def api_clips(self, request: web.Request) -> web.Response:
        """GET: how many wake word clips are kept. POST {"action": "record", "seconds": 60, "device"?}
        starts record mode (after a spoken prompt). POST {"action": "delete"} deletes them all."""
        if request.method == "POST":
            body = await request.json() if request.can_read_body else {}
            action = body.get("action")
            if action == "delete":
                return web.json_response({"deleted": self.clips.delete_all()})
            if action == "record":
                secs = max(10, min(int(body.get("seconds") or 60), 300))
                devices = [body["device"]] if body.get("device") else list(self.clients)
                for d in devices:
                    c = self.clients.get(d)
                    if c:
                        self.pending_record[d] = secs
                        asyncio.create_task(self.speak(c, f"When I stop talking, I will record for {secs} seconds. "
                                                          "Say the wake word again and again, with a pause each time."))
                return web.json_response({"recording": devices, "seconds": secs})
        return web.json_response({"enabled": self.clips.enabled, "max_per_kind": self.clips.max,
                                  "folder": str(self.clips.root), "counts": self.clips.counts()})

    async def api_mute(self, request: web.Request) -> web.Response:
        """GET: {"muted": bool}. POST {"on": true|false}: mute or unmute the microphone."""
        if request.method == "POST":
            body = await request.json() if request.can_read_body else {}
            await self.set_muted(bool(body.get("on", True)), "dashboard")
        return web.json_response({"muted": self.muted})

    async def api_history(self, request: web.Request) -> web.Response:
        """Conversation log, oldest first. ?after=<id> returns only newer entries; without it, the last 50."""
        raw = request.query.get("after")
        if raw:
            items = [h for h in self.history if h["id"] > int(raw)]
        else:
            items = list(self.history)[-50:]
        items = [h for h in items if h["role"] != "wake"]
        return web.json_response({
            "state": self.phase(),
            "items": items,
            "muted": self.muted,
            "last_id": self.history_seq,
            "devices": {n: c.phase for n, c in self.clients.items()},
        })

    async def api_forget_conversation(self, request: web.Request) -> web.Response:
        body = await request.json() if request.can_read_body else {}
        self.brain.forget(str(body.get("channel") or "api"))
        return web.json_response({"ok": True})

    async def page(self, request: web.Request) -> web.StreamResponse:
        return web.FileResponse(STATIC / "test.html")

    # ---------- reminders ----------
    def _load_reminders(self) -> list[dict]:
        try:
            return json.loads(self.reminders_file.read_text())
        except Exception:
            return []

    def _save_reminders(self) -> None:
        self.reminders_file.write_text(json.dumps(self.reminders, indent=1))

    async def api_reminder_add(self, request: web.Request) -> web.Response:
        body = await request.json()
        secs = float(body.get("in_seconds") or 0)
        text = str(body.get("text") or "Reminder").strip()
        if secs <= 0:
            return web.json_response({"error": "in_seconds must be positive"}, status=400)
        item = {"id": self.next_reminder_id, "at": time.time() + secs, "text": text, "device": body.get("device")}
        self.next_reminder_id += 1
        self.reminders.append(item)
        self._save_reminders()
        when = time.strftime("%I:%M %p", time.localtime(item["at"])).lstrip("0")
        return web.json_response({"id": item["id"], "text": f"Reminder #{item['id']} set for {when}."})

    async def api_reminder_list(self, request: web.Request) -> web.Response:
        return web.json_response({"items": sorted(self.reminders, key=lambda r: r["at"])})

    async def api_reminder_cancel(self, request: web.Request) -> web.Response:
        body = await request.json()
        rid = int(body.get("id") or 0)
        before = len(self.reminders)
        self.reminders = [r for r in self.reminders if r["id"] != rid]
        self._save_reminders()
        ok = len(self.reminders) < before
        return web.json_response({"text": f"Cancelled reminder #{rid}." if ok else f"No reminder #{rid}."})

    async def reminder_loop(self) -> None:
        while True:
            await asyncio.sleep(2)
            now = time.time()
            for r in [r for r in self.reminders if r["at"] <= now]:
                spoken = await self.speak_on(r.get("device"), f"Reminder: {r['text']}")
                if spoken:
                    self.log_event("reply", f"Reminder: {r['text']}", "reminder")
                if spoken or now - r["at"] > 600:  # nobody listening for 10 minutes: give up
                    self.reminders = [x for x in self.reminders if x["id"] != r["id"]]
                    self._save_reminders()

    # ---------- app ----------
    def app(self) -> web.Application:
        app = web.Application(middlewares=[self.cors_mw, self.auth_mw])
        app.router.add_get("/", self.page)
        app.router.add_get("/stream", self.ws_stream)
        app.router.add_post("/api/ask", self.api_ask)
        app.router.add_post("/api/say", self.api_say)
        app.router.add_get("/api/tts", self.api_tts)
        app.router.add_get("/api/health", self.api_health)
        app.router.add_post("/api/forget", self.api_forget_conversation)
        app.router.add_get("/api/events", self.api_events)
        app.router.add_post("/api/stop", self.api_stop)
        app.router.add_route("GET", "/api/clips", self.api_clips)
        app.router.add_route("POST", "/api/clips", self.api_clips)
        app.router.add_route("GET", "/api/mute", self.api_mute)
        app.router.add_route("POST", "/api/mute", self.api_mute)
        app.router.add_get("/api/history", self.api_history)
        app.router.add_post("/api/reminders", self.api_reminder_add)
        app.router.add_post("/api/reminders/list", self.api_reminder_list)
        app.router.add_post("/api/reminders/cancel", self.api_reminder_cancel)

        async def start_bg(app):
            app["reminders"] = asyncio.create_task(self.reminder_loop())
            self.brain.warm_up()

        async def stop_bg(app):
            app["reminders"].cancel()
            self.brain.close_all()

        async def close_connections(app):
            # Without this a restart waits up to 90 s for open phone sockets and dashboard streams.
            self.brain.close_all()
            for q in list(self.listeners):
                q.put_nowait(("bye", {}))
            for c in list(self.clients.values()):
                await c.ws.close(code=1001, message=b"restarting")

        app.on_shutdown.append(close_connections)
        app.on_startup.append(start_bg)
        app.on_cleanup.append(stop_bg)
        return app


def main() -> None:
    ap = argparse.ArgumentParser(description="Sehra voice assistant brain")
    ap.add_argument("--config", help="path to config.toml (default ~/.config/sehra/config.toml)")
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args()
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(name)s %(levelname)s %(message)s")
    logging.getLogger("faster_whisper").setLevel(logging.WARNING)
    logging.getLogger("aiohttp.access").setLevel(logging.WARNING)
    if args.config:
        os.environ["SEHRA_CONFIG"] = os.path.expanduser(args.config)
    cfg = config_mod.load()
    if cfg["wake"].get("log_overheard"):
        logging.getLogger("sehra.listen").setLevel(logging.DEBUG)
    if cfg.path is None:
        log.warning("No config file found at %s, using defaults", config_mod.config_path())
    if not cfg["server"]["token"]:
        log.warning("No token set in config.toml: anyone on your network can use Sehra")
    sehra = Sehra(cfg)
    web.run_app(sehra.app(), host=cfg["server"]["host"], port=int(cfg["server"]["port"]), print=None,
                shutdown_timeout=5)


if __name__ == "__main__":
    main()
