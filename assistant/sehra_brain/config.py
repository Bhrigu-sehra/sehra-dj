"""Loads config.toml and fills in defaults, so a small config file is enough."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any

try:
    import tomllib  # Python 3.11+
except ModuleNotFoundError:  # pragma: no cover
    import tomli as tomllib  # type: ignore

BASE_DIR = Path(__file__).resolve().parent.parent  # the assistant/ folder

DEFAULTS: dict[str, Any] = {
    "server": {
        "host": "0.0.0.0",
        "port": 8765,
        "token": "",
        "data_dir": "~/.local/share/sehra",
    },
    "wake": {
        # "whisper": a small Whisper model listens for the name in anything that sounds like speech.
        # "openwakeword": a dedicated wake word model (much lighter on CPU, reacts at once).
        "engine": "whisper",
        # Spellings Whisper uses for "Sehra". Common words like "sara" or "sarah" cause false wakes.
        "words": ["sehra", "sehraa", "sehera", "sehrah", "zehra", "sahra"],
        "whisper_model": "tiny",
        # A built-in phrase (hey_jarvis, alexa, hey_mycroft, hey_rhasspy) or a path to your own .onnx
        "openwakeword_model": "hey_jarvis",
        "openwakeword_threshold": 0.5,
        # How many 80 ms frames in a row must pass the threshold. 2 or 3 cuts false wakes from music.
        "openwakeword_patience": 2,
        # When Sehra's reply ends with a question, open the mic again (with a beep) so you can just answer.
        "listen_after_question": True,
        # Keep short clips of wakes and near misses on the NAS (data_dir/wake_clips) to retrain the
        # wake word on your voice. Newest clips_max of each kind are kept; nothing leaves the NAS.
        "save_clips": True,
        "clips_max": 500,
        "vad_level": 2,
        # Log every sentence the wake check hears. Handy when tuning, but it writes down room talk.
        "log_overheard": False,
    },
    "stt": {
        "model": "small",
        # "en,hi" understands English and Hindi (Hindi comes out in Devanagari). Hindi needs "small" or bigger.
        "language": "en,hi",
        "threads": 4,
        # 1 is fastest. 2 to 5 can be a little more accurate but slower on an i3.
        "beam_size": 1,
        "initial_prompt": "Hey Sehra.",
    },
    "tts": {
        "voice": "en_US-lessac-medium",
        "voices_dir": "~/.local/share/sehra/voices",
        "speed": 1.0,
        # Speaker number for voices with many speakers (the number in brackets on the Piper samples page).
        "speaker": -1,
    },
    "claude": {
        "command": "claude",
        "model": "haiku",
        "home_dir": "",  # defaults to <data_dir>/home
        "follow_up_minutes": 5,
        # Keep Claude Code running between questions so answers start sooner (uses ~200 MB of RAM).
        "keep_warm": True,
        # Let Claude search the web for questions like "who is ..." (read only).
        "allow_web": True,
        "timeout_seconds": 120,
        "allow_shell": False,
    },
    "server_tools": {
        "restartable": ["jellyfin"],
        "docker_command": "docker",
        "disks": ["/"],
    },
    "tuya": {
        "devices_file": "~/.local/share/sehra/tuya/devices.json",
        "aliases": {},
    },
    "camera": {
        "url": "",
        "api_key": "",
    },
    "jellyfin": {
        # Runs on the same NAS. The key: Jellyfin Dashboard > API Keys > +.
        "url": "http://127.0.0.1:8097",
        "api_key": "",
        # Whose play counts and favourites to use. Empty: the Jellyfin admin user.
        "user": "",
        # Pause Sehra DJ while you talk to Sehra, then carry on.
        "pause_on_wake": True,
    },
}


def _merge(base: dict, extra: dict) -> dict:
    out = dict(base)
    for k, v in extra.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = _merge(out[k], v)
        else:
            out[k] = v
    return out


class Config:
    def __init__(self, data: dict, path: Path | None):
        self.data = data
        self.path = path

    def __getitem__(self, section: str) -> dict:
        return self.data[section]

    def path_of(self, section: str, key: str) -> Path:
        return Path(os.path.expanduser(str(self.data[section][key])))

    @property
    def data_dir(self) -> Path:
        p = self.path_of("server", "data_dir")
        p.mkdir(parents=True, exist_ok=True)
        return p

    @property
    def home_dir(self) -> Path:
        raw = self.data["claude"].get("home_dir") or str(self.data_dir / "home")
        p = Path(os.path.expanduser(raw))
        p.mkdir(parents=True, exist_ok=True)
        return p

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.data['server']['port']}"


def config_path() -> Path:
    env = os.environ.get("SEHRA_CONFIG")
    if env:
        return Path(os.path.expanduser(env))
    return Path(os.path.expanduser("~/.config/sehra/config.toml"))


def load(path: Path | None = None) -> Config:
    path = path or config_path()
    data: dict = {}
    if path.exists():
        with open(path, "rb") as f:
            data = tomllib.load(f)
    return Config(_merge(DEFAULTS, data), path if path.exists() else None)
