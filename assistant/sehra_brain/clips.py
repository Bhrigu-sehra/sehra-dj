"""Wake word clips kept on the NAS, to retrain the wake word on your own voice.

Three kinds, each a folder of 16 kHz mono WAV files under <data_dir>/wake_clips/:
  hits  - about 2.5 s ending where the wake word fired (mostly you saying it, sometimes a false wake)
  near  - bursts that almost woke it (often you, missed; sometimes TV or music)
  mine  - clips you recorded on purpose with "record" mode (POST /api/clips/record)
Only the newest `max_per_kind` of each are kept. Nothing leaves the NAS unless you copy it.
"""
from __future__ import annotations

import logging
import shutil
import time
import wave
from pathlib import Path

log = logging.getLogger("sehra.clips")
KINDS = ("hits", "near", "mine")


class ClipStore:
    def __init__(self, root: Path, enabled: bool = True, max_per_kind: int = 500):
        self.root = Path(root)
        self.enabled = enabled
        self.max = max(10, int(max_per_kind))

    def save(self, kind: str, pcm16: bytes, device: str = "", score: float | None = None) -> Path | None:
        if (not self.enabled and kind != "mine") or kind not in KINDS or len(pcm16) < 3200:
            return None
        d = self.root / kind
        d.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y%m%d-%H%M%S") + f"-{int(time.time() * 1000) % 1000:03d}"
        name = f"{stamp}_{device or 'phone'}" + (f"_{score:.2f}" if score is not None else "") + ".wav"
        path = d / name
        with wave.open(str(path), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(16000)
            w.writeframes(pcm16)
        files = sorted(d.glob("*.wav"))
        for old in files[: max(0, len(files) - self.max)]:
            old.unlink(missing_ok=True)
        return path

    def counts(self) -> dict:
        return {k: len(list((self.root / k).glob("*.wav"))) if (self.root / k).exists() else 0 for k in KINDS}

    def delete_all(self) -> dict:
        before = self.counts()
        shutil.rmtree(self.root, ignore_errors=True)
        log.info("deleted all wake word clips %s", before)
        return before
