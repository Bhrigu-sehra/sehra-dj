"""Speech to text with faster-whisper. One small model for spotting the wake word, one better one for commands."""
from __future__ import annotations

import logging
import threading

import numpy as np

log = logging.getLogger("sehra.stt")


class Transcriber:
    def __init__(self, model: str, language: str | None, threads: int, initial_prompt: str = ""):
        from faster_whisper import WhisperModel

        log.info("Loading Whisper model %r (first run downloads it)", model)
        self.model = WhisperModel(model, device="cpu", compute_type="int8", cpu_threads=threads)
        # "en", "hi", or a list like "en,hi": Whisper then picks the likelier of those for each
        # command (one extra quick pass). Empty means any language, which on short clips often
        # guesses Urdu or Punjabi for Hindi and writes the wrong script.
        langs = [x.strip() for x in (language or "").replace(" ", ",").split(",") if x.strip()]
        self.language = langs[0] if len(langs) == 1 else None
        self.choices = langs if len(langs) > 1 else []
        self.initial_prompt = initial_prompt or None
        # CTranslate2 models are not happy being used from several threads at once.
        self.lock = threading.Lock()

    def transcribe(self, pcm16: bytes, beam_size: int = 1, strict: bool = False) -> str:
        """pcm16: raw 16 kHz mono signed 16-bit little-endian audio."""
        audio = np.frombuffer(pcm16, dtype=np.int16).astype(np.float32) / 32768.0
        if audio.size < 1600:  # under 0.1 s
            return ""
        with self.lock:
            language = self.language
            if self.choices and not strict:
                _, _, probs = self.model.detect_language(audio)
                p = dict(probs)
                # Hindi spoken casually is often scored as Urdu: count it as Hindi.
                if "hi" in self.choices:
                    p["hi"] = p.get("hi", 0) + p.get("ur", 0)
                language = max(self.choices, key=lambda c: p.get(c, 0))
                log.info("language: %s (%s)", language, ", ".join(f"{c} {p.get(c, 0):.2f}" for c in self.choices))
            elif self.choices:
                language = self.choices[0]
            segments, _info = self.model.transcribe(
                audio,
                language=language,
                beam_size=beam_size,
                vad_filter=False,
                condition_on_previous_text=False,
                initial_prompt=None if strict else self.initial_prompt,
                without_timestamps=True,
            )
            parts = []
            for seg in segments:
                # In strict mode (wake word checks) drop what Whisper itself thinks is noise or a guess.
                if strict and (seg.no_speech_prob > 0.5 or seg.avg_logprob < -1.0):
                    continue
                parts.append(seg.text.strip())
            text = " ".join(parts).strip()
        return text
