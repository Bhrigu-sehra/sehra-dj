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
        self.language = language or None
        self.initial_prompt = initial_prompt or None
        # CTranslate2 models are not happy being used from several threads at once.
        self.lock = threading.Lock()

    def transcribe(self, pcm16: bytes, beam_size: int = 1) -> str:
        """pcm16: raw 16 kHz mono signed 16-bit little-endian audio."""
        audio = np.frombuffer(pcm16, dtype=np.int16).astype(np.float32) / 32768.0
        if audio.size < 1600:  # under 0.1 s
            return ""
        with self.lock:
            segments, _info = self.model.transcribe(
                audio,
                language=self.language,
                beam_size=beam_size,
                vad_filter=False,
                condition_on_previous_text=False,
                initial_prompt=self.initial_prompt,
                without_timestamps=True,
            )
            text = " ".join(s.text.strip() for s in segments).strip()
        return text
