"""Text to speech with Piper. Returns complete WAV files."""
from __future__ import annotations

import io
import logging
import re
import threading
import wave
from pathlib import Path

log = logging.getLogger("sehra.tts")

try:  # piper-tts 1.4+ renamed the package
    from piper_tts import PiperVoice  # type: ignore
    from piper_tts.config import SynthesisConfig  # type: ignore
except ImportError:  # pragma: no cover
    from piper import PiperVoice  # type: ignore

    try:
        from piper.config import SynthesisConfig  # type: ignore
    except ImportError:
        SynthesisConfig = None  # type: ignore


def _download(voice: str, folder: Path) -> None:
    try:
        from piper_tts.download_voices import download_voice  # type: ignore
    except ImportError:  # pragma: no cover
        from piper.download_voices import download_voice  # type: ignore
    log.info("Downloading Piper voice %s", voice)
    download_voice(voice, folder)


def clean_for_speech(text: str) -> str:
    """Claude is told not to use markdown, but strip any that slips through so Piper doesn't read symbols."""
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"[*_`#>|]+", " ", text)
    text = re.sub(r"^\s*[-•]\s+", "", text, flags=re.M)
    return re.sub(r"\s+", " ", text).strip()


class Speaker:
    def __init__(self, voice: str, voices_dir: Path, speed: float = 1.0, speaker: int | None = None):
        voices_dir.mkdir(parents=True, exist_ok=True)
        model = Path(voice) if voice.endswith(".onnx") else voices_dir / f"{voice}.onnx"
        if not model.exists():
            _download(voice, voices_dir)
        self.voice = PiperVoice.load(str(model))
        self.speed = speed
        self.speaker = speaker  # for voices with many speakers, like en_GB-vctk-medium
        self.lock = threading.Lock()

    def wav(self, text: str) -> bytes:
        text = clean_for_speech(text) or "Okay."
        buf = io.BytesIO()
        with self.lock, wave.open(buf, "wb") as wf:
            syn = None
            if SynthesisConfig is not None and ((self.speed and self.speed != 1.0) or self.speaker is not None):
                syn = SynthesisConfig(length_scale=1.0 / (self.speed or 1.0), speaker_id=self.speaker)
            if hasattr(self.voice, "synthesize_wav"):
                self.voice.synthesize_wav(text, wf, syn_config=syn)
            else:  # piper-tts 1.2
                self.voice.synthesize(text, wf)
        return buf.getvalue()


def wav_seconds(data: bytes) -> float:
    try:
        with wave.open(io.BytesIO(data)) as wf:
            return wf.getnframes() / float(wf.getframerate())
    except Exception:
        return 5.0
