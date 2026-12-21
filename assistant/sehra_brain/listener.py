"""Turns a continuous mic stream into commands.

States for each connected phone:
  idle       waiting for "Hey Sehra"
  listening  recording what you say after the name
  busy       thinking or speaking; mic audio is ignored so Sehra doesn't hear itself

Wake word engines:
  whisper       every burst of speech (up to ~2 s) goes through a tiny Whisper model, and Sehra wakes
                if the name is in the first few words. Works out of the box, costs some CPU when the TV is on.
  openwakeword  a small dedicated model checks every 80 ms. Very light, near instant, few false wakes.
                Built-in phrases: hey_jarvis, alexa, hey_mycroft, hey_rhasspy (or your own .onnx).
"""
from __future__ import annotations

import asyncio
import collections
import logging
import re
import time
from typing import Awaitable, Callable

import numpy as np
import webrtcvad

log = logging.getLogger("sehra.listen")

RATE = 16000
BYTES_PER_SEC = RATE * 2
VAD_FRAME = 320 * 2  # 20 ms of 16-bit audio

PREROLL = 0.4          # seconds kept from before speech starts
WAKE_WINDOW = 2.0      # seconds of speech checked for the name at a time
END_SILENCE = 0.8      # silence that ends a command
WAKE_END_SILENCE = 0.35
MAX_COMMAND = 15.0
MIN_COMMAND_SPEECH = 0.3  # seconds of voiced audio before a command counts as started
WAIT_FOR_COMMAND = 6.0  # after "Hey Sehra" alone, how long to wait for the command


def normalise(text: str) -> list[str]:
    return re.sub(r"[^a-z0-9' ]+", " ", text.lower()).split()


GREETINGS = {"hey", "hi", "hay", "he", "ok", "okay", "a"}
# What Whisper writes for "Sehra" when it mishears. Only accepted right after "hey" (or glued to it),
# so a plain "Sarah" in conversation or on TV doesn't wake Sehra.
LOOSE = {"sarah", "sara", "sera", "zara", "sahara", "sehar", "seher", "saira", "sira", "serra", "sierra", "zehra"}


def _sounds_like_sehra(word: str) -> bool:
    import difflib

    return word in LOOSE or difflib.SequenceMatcher(None, word, "sehra").ratio() >= 0.75


def find_wake(text: str, words: set[str], within: int = 5) -> int | None:
    """Index of the word after the wake word, or None.

    Wakes on an exact spelling of the name anywhere in the first few words, or on "hey" followed by
    something that sounds like Sehra ("Hey Sarah"), or both glued together ("Isera", "Heysara").
    """
    toks = normalise(text)
    # "Hey Sehra" said on its own often comes out as "He said." Only accept that when it's the whole
    # phrase (you paused after it), since "he said ..." is common in normal talk.
    if toks in (["he", "said"], ["hey", "said"], ["hi", "said"], ["he", "sad"], ["hey", "sir"], ["hey", "sarah"]):
        return len(toks)
    for i, t in enumerate(toks[:within]):
        if t in words:
            return i + 1
        if t in GREETINGS and i + 1 < len(toks) and _sounds_like_sehra(toks[i + 1]):
            return i + 2
        for g in ("hey", "hi", "i", "a", "he"):
            if t.startswith(g) and len(t) > len(g) + 2 and _sounds_like_sehra(t[len(g):]):
                return i + 1
    return None


def strip_wake(text: str, words: set[str]) -> str:
    """Drop everything up to and including the wake word ("Hey Sehra, lights on" -> "lights on").
    Repeats, so "Hey Sehra. Hey Sehra." leaves nothing."""
    for _ in range(4):
        rest = _strip_once(text, words)
        if rest == text.strip():
            return rest
        text = rest
        if not text:
            return ""
    return text


def _strip_once(text: str, words: set[str]) -> str:
    raw = text.split()
    idx = find_wake(" ".join(raw[:8]), words, within=6)
    if idx is None:
        return text.strip()
    # find_wake counts normalised tokens; map back by re-normalising each raw word
    count = 0
    for i, w in enumerate(raw):
        count += len(normalise(w))
        if count >= idx:
            return " ".join(raw[i + 1:]).strip(" ,.!?")
    return ""


def strip_leading(text: str, words: set[str]) -> str:
    """For a dedicated wake word model: drop only a leading "Hey Jarvis" / "Jarvis," if Whisper caught it.
    Names elsewhere in the sentence ("find Sehra on LinkedIn") are left alone."""
    raw = text.split()
    i = 0
    while i < len(raw) and i < 4:
        toks = normalise(raw[i])
        if toks and all(t in GREETINGS or t in words for t in toks):
            i += 1
        else:
            break
    if i and not any(t in words for w in raw[:i] for t in normalise(w)):
        return text.strip()  # only a greeting like "Hey", keep it as said
    return " ".join(raw[i:]).strip(" ,.!?") if i else text.strip()


class VoiceSession:
    def __init__(
        self,
        name: str,
        *,
        wake_engine: str,
        wake_words: list[str],
        vad_level: int,
        wake_stt,                # Transcriber or None
        command_stt,             # Transcriber
        oww=None,                # openwakeword Model or None
        oww_threshold: float = 0.5,
        oww_patience: int = 2,
        on_event: Callable[[dict], Awaitable[None]],
        on_command: Callable[["VoiceSession", str], Awaitable[None]],
        push_to_talk: bool = False,
        beam_size: int = 1,
        on_clip: Callable[[str, bytes, float | None], None] | None = None,
    ):
        self.beam_size = beam_size
        # Wake word clips for retraining on your voice: the last few seconds of audio while idle.
        self.on_clip = on_clip
        self.recent: collections.deque[bytes] = collections.deque(maxlen=40)  # ~3.2 s of 80 ms chunks
        self.record_until = 0.0            # "record" mode: save each thing you say, don't wake
        self.rec_seg: bytearray | None = bytearray()
        self.rec_silence = 0.0
        self.rec_count = 0
        self.name = name
        self.engine = wake_engine
        self.words = {w.lower() for w in wake_words}
        self.vad = webrtcvad.Vad(vad_level)
        self.wake_stt = wake_stt
        self.command_stt = command_stt
        self.oww = oww
        self.oww_threshold = oww_threshold
        self.oww_patience = max(1, oww_patience)  # frames in a row above the threshold (80 ms each)
        self.oww_hits = 0
        self.oww_peak = 0.0
        self.oww_peak_at = 0.0
        self.on_event = on_event
        self.on_command = on_command
        self.push_to_talk = push_to_talk

        self.state = "idle"
        self.busy_until = 0.0
        self.preroll: collections.deque[bytes] = collections.deque(maxlen=int(PREROLL / 0.02))
        self.seg = bytearray()          # current speech segment
        self.seg_speech = 0.0           # seconds of voiced audio in seg
        self.silence = 0.0              # trailing silence in seconds
        self.checked_upto = 0           # bytes of seg already checked for the wake word
        self.checking = False
        self.listen_started = 0.0
        self.heard_speech = False
        self.retried = False
        self.vad_rest = b""
        self.loop = asyncio.get_running_loop()

    # ---------- helpers ----------
    def _voiced(self, chunk: bytes) -> tuple[int, int]:
        data = self.vad_rest + chunk
        n = len(data) // VAD_FRAME
        voiced = 0
        for i in range(n):
            try:
                if self.vad.is_speech(data[i * VAD_FRAME:(i + 1) * VAD_FRAME], RATE):
                    voiced += 1
            except Exception:
                pass
        self.vad_rest = data[n * VAD_FRAME:]
        return voiced, n

    def _reset(self) -> None:
        self.seg = bytearray()
        self.seg_speech = 0.0
        self.silence = 0.0
        self.checked_upto = 0
        self.heard_speech = False

    def set_busy(self, seconds: float) -> None:
        self.state = "busy"
        self.busy_until = time.time() + seconds
        self._reset()
        self.preroll.clear()

    def done_speaking(self) -> None:
        if self.state == "busy":
            self.state = "idle"
            self._reset()
            self.preroll.clear()
            if self.oww is not None:
                self.oww.reset()

    async def push_to_talk_start(self) -> None:
        self.preroll.clear()
        await self.start_listening(keep_audio=False)

    async def start_listening(self, keep_audio: bool, retry: bool = False) -> None:
        if not retry:
            self.retried = False
        self.state = "listening"
        self.listen_started = time.time()
        if not keep_audio:
            self._reset()
        await self.on_event({"type": "wake"})

    # ---------- input ----------
    async def feed(self, chunk: bytes) -> None:
        if self.state == "busy":
            if time.time() > self.busy_until:  # the phone never said "played"
                self.done_speaking()
            else:
                return
        voiced, n = self._voiced(chunk)
        dur = len(chunk) / BYTES_PER_SEC
        is_speech = n > 0 and voiced * 2 >= n

        if self.state == "idle":
            if self.push_to_talk:
                return
            if self.engine == "openwakeword" and self.oww is not None:
                await self._feed_oww(chunk, is_speech)
                return
            await self._feed_idle_whisper(chunk, dur, is_speech)
        elif self.state == "listening":
            await self._feed_listening(chunk, dur, is_speech)

    def _recent_audio(self, seconds: float) -> bytes:
        audio = b"".join(self.recent)
        return audio[-int(seconds * BYTES_PER_SEC) // 2 * 2:]

    def start_recording(self, seconds: float) -> None:
        self.record_until = time.time() + seconds
        self.rec_seg = bytearray()
        self.rec_silence = 0.0
        self.rec_count = 0

    def _feed_record(self, chunk: bytes, is_speech: bool) -> None:
        """Record mode: every separate thing you say (0.4 s to 3 s long) becomes one clip."""
        dur = len(chunk) / BYTES_PER_SEC
        if self.rec_seg is None:  # skipping a long stretch of talk until the next pause
            if not is_speech:
                self.rec_seg = bytearray()
            return
        if is_speech:
            if not self.rec_seg:
                self.rec_seg += b"".join(list(self.recent)[-4:-1])  # a little audio from just before
            self.rec_seg += chunk
            self.rec_silence = 0.0
        elif self.rec_seg:
            self.rec_seg += chunk
            self.rec_silence += dur
            if self.rec_silence >= 0.4:
                length = len(self.rec_seg) / BYTES_PER_SEC
                if 0.6 <= length <= 3.5 and self.on_clip:
                    self.on_clip("mine", bytes(self.rec_seg), None)
                    self.rec_count += 1
                self.rec_seg = bytearray()
                self.rec_silence = 0.0
        if self.rec_seg is not None and len(self.rec_seg) > 4 * BYTES_PER_SEC:  # too long for a wake word
            self.rec_seg = None

    async def _feed_oww(self, chunk: bytes, is_speech: bool = False) -> None:
        self.recent.append(chunk)
        if self.record_until:
            if time.time() < self.record_until:
                self._feed_record(chunk, is_speech)
                self.oww.predict(np.frombuffer(chunk, dtype=np.int16))  # keep its state moving
                return
            self.record_until = 0.0
            await self.on_event({"type": "recorded", "count": self.rec_count})
            self.oww.reset()
        audio = np.frombuffer(chunk, dtype=np.int16)
        scores = self.oww.predict(audio)
        score = max(scores.values()) if scores else 0.0
        if score >= self.oww_threshold:
            self.oww_hits += 1
        else:
            self.oww_hits = 0
        if score > 0.1:
            self.oww_peak = max(self.oww_peak, score)
            self.oww_peak_at = time.time()
        elif self.oww_peak and time.time() - self.oww_peak_at > 1.0:
            # A burst that looked a bit like the wake word but didn't wake it. Only the score is logged.
            log.info("[%s] near miss: score %.2f (threshold %.2f)", self.name, self.oww_peak, self.oww_threshold)
            if self.on_clip and self.oww_peak >= 0.2:
                self.on_clip("near", self._recent_audio(3.0), self.oww_peak)
            self.oww_peak = 0.0
        if self.oww_hits >= self.oww_patience:
            log.info("[%s] wake word (openwakeword, score %.2f, %d frames)", self.name, score, self.oww_hits)
            if self.on_clip:
                self.on_clip("hits", self._recent_audio(2.5), score)
            self.recent.clear()
            self.oww.reset()
            self.oww_hits = 0
            self.oww_peak = 0.0
            await self.start_listening(keep_audio=False)

    async def _feed_idle_whisper(self, chunk: bytes, dur: float, is_speech: bool) -> None:
        if not self.seg:
            if is_speech:
                self.seg = bytearray(b"".join(self.preroll))
                self.seg += chunk
                self.seg_speech = dur
                self.silence = 0.0
            else:
                self.preroll.append(chunk)
            return
        self.seg += chunk
        if is_speech:
            self.seg_speech += dur
            self.silence = 0.0
        else:
            self.silence += dur
        if len(self.seg) > 30 * BYTES_PER_SEC and not self.checking:  # endless TV chatter: keep the tail only
            drop = len(self.seg) - BYTES_PER_SEC
            del self.seg[:drop]
            self.checked_upto = max(0, self.checked_upto - drop)
        unchecked = (len(self.seg) - self.checked_upto) / BYTES_PER_SEC
        ended = self.silence >= WAKE_END_SILENCE
        if not self.checking and (unchecked >= WAKE_WINDOW or (ended and self.seg_speech >= 0.3)):
            start = max(0, self.checked_upto - int(0.5 * BYTES_PER_SEC))  # small overlap
            window = bytes(self.seg[start:])
            self.checked_upto = len(self.seg)
            self.checking = True
            asyncio.create_task(self._check_wake(window))
        if ended and not self.checking:
            self._reset()
            self.preroll.clear()

    async def _check_wake(self, window: bytes) -> None:
        try:
            text = await self.loop.run_in_executor(None, lambda: self.wake_stt.transcribe(window, 1, True))
        except Exception:
            log.exception("wake check failed")
            text = ""
        finally:
            self.checking = False
        if self.state != "idle":
            return
        if text:
            # Only at --verbose: otherwise every overheard sentence would end up in the system log.
            log.debug("[%s] (wake check) heard: %r", self.name, text)
        if find_wake(text, self.words) is not None:
            log.info("[%s] wake word in: %r", self.name, text)
            # Keep the audio: "Hey Sehra, lights on" in one breath is common.
            await self.start_listening(keep_audio=True)
            self.heard_speech = True
        elif self.silence >= WAKE_END_SILENCE:
            self._reset()
            self.preroll.clear()

    async def _feed_listening(self, chunk: bytes, dur: float, is_speech: bool) -> None:
        self.seg += chunk
        if is_speech:
            self.seg_speech += dur
            # A click or a cough right after the beep shouldn't count as "you started talking".
            if self.seg_speech >= MIN_COMMAND_SPEECH:
                self.heard_speech = True
            self.silence = 0.0
        else:
            self.silence += dur
        waited = time.time() - self.listen_started
        if self.push_to_talk:
            if waited > MAX_COMMAND + 15:
                await self.finish()
            return
        if not self.heard_speech:
            if waited > WAIT_FOR_COMMAND:
                log.info("[%s] nothing said after the wake word", self.name)
                self.state = "idle"
                self._reset()
                await self.on_event({"type": "idle"})
            return
        if self.silence >= END_SILENCE or waited > MAX_COMMAND:
            await self.finish()

    async def finish(self) -> None:
        """End of the command: transcribe it and hand it on."""
        audio = bytes(self.seg)
        self.set_busy(120)
        await self.on_event({"type": "thinking"})
        t = time.time()
        text = await self.loop.run_in_executor(None, self.command_stt.transcribe, audio, self.beam_size)
        log.info("[%s] speech to text took %.1fs for %.1fs of audio", self.name, time.time() - t,
                 len(audio) / BYTES_PER_SEC)
        if self.state != "busy":  # stopped (power button) while transcribing
            return
        if self.engine == "whisper":
            command = strip_wake(text, self.words)
        else:
            command = strip_leading(text, self.words)
        log.info("[%s] heard %r -> command %r", self.name, text, command)
        if not command or len(normalise(command)) == 0:
            if self.engine == "whisper":
                again = find_wake(text, self.words) is not None
            else:
                # Woke up but caught nothing usable (you paused, or a noise ended it early): listen once more.
                again = not self.retried
            if again and not self.push_to_talk:
                self.retried = True
                log.info("[%s] nothing usable heard, listening again", self.name)
                # Only the name was said: listen once more for the actual command.
                self.state = "idle"
                await self.start_listening(keep_audio=False, retry=True)  # beeps again: your cue to talk
                return
            self.done_speaking()
            if self.engine != "whisper" and not self.push_to_talk:
                await self.on_event({"type": "error", "text": "Didn't catch that"})  # low tone on the phone
            await self.on_event({"type": "idle"})
            return
        await self.on_command(self, command)
