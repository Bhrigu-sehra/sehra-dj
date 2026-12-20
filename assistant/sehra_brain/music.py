"""Music by voice: plays and controls Sehra DJ (Mac, Windows) through Jellyfin's remote control.

Sehra DJ keeps a session open with Jellyfin and says it can be controlled. Sehra finds that
session (by device name, or the one playing or used last), searches the library, and sends
Play / Pause / Next / volume commands through Jellyfin's API. Needs a Jellyfin API key:
Jellyfin Dashboard > API Keys > +.
"""
from __future__ import annotations

import difflib
import json
import logging
import random
import re
import urllib.error
import urllib.parse
import urllib.request

log = logging.getLogger("sehra.music")

PLAYSTATE = {"pause": "Pause", "resume": "Unpause", "play": "Unpause", "toggle": "PlayPause",
             "next": "NextTrack", "skip": "NextTrack", "previous": "PreviousTrack", "back": "PreviousTrack",
             "stop": "Stop"}
GENERAL = {"volume_up": "VolumeUp", "louder": "VolumeUp", "volume_down": "VolumeDown", "quieter": "VolumeDown",
           "mute": "Mute", "unmute": "Unmute"}


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9 ]+", " ", (s or "").lower()).strip()


class Music:
    def __init__(self, url: str, api_key: str, timeout: float = 5.0):
        self.url = (url or "").rstrip("/")
        self.key = api_key or ""
        self.timeout = timeout

    @property
    def ready(self) -> bool:
        return bool(self.url and self.key)

    # ---------- HTTP ----------
    def _req(self, method: str, path: str, query: dict | None = None, body: dict | None = None):
        if not self.ready:
            raise RuntimeError("Music isn't set up yet: add the Jellyfin url and api_key under [jellyfin] in config.toml.")
        q = urllib.parse.urlencode({k: v for k, v in (query or {}).items() if v is not None})
        url = f"{self.url}/{path.lstrip('/')}" + (f"?{q}" if q else "")
        data = json.dumps(body).encode() if body is not None else (b"" if method == "POST" else None)
        req = urllib.request.Request(url, data=data, method=method, headers={
            "Authorization": f'MediaBrowser Client="Sehra", Device="taikhana", DeviceId="sehra-voice", Version="1.0", Token="{self.key}"',
            "Content-Type": "application/json", "Accept": "application/json",
        })
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                raw = r.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            raise RuntimeError(f"Jellyfin said {e.code} for {path}") from e
        except urllib.error.URLError as e:
            raise RuntimeError(f"Couldn't reach Jellyfin at {self.url}: {e.reason}") from e

    # ---------- players ----------
    def players(self) -> list[dict]:
        """Sessions that can be told to play music (Sehra DJ on a Mac or PC, Jellyfin web, ...)."""
        out = []
        for s in self._req("GET", "Sessions", {"ActiveWithinSeconds": 3600}) or []:
            caps = s.get("Capabilities") or {}
            if not s.get("SupportsRemoteControl") or "Audio" not in (caps.get("PlayableMediaTypes") or s.get("PlayableMediaTypes") or []):
                continue
            if s.get("DeviceId") == "sehra-voice":
                continue
            out.append(s)
        return out

    @staticmethod
    def _label(s: dict) -> str:
        return f"{s.get('Client', 'Player')} on {s.get('DeviceName', 'unknown device')}"

    def pick(self, device: str | None = None) -> dict:
        ps = self.players()
        if not ps:
            raise RuntimeError("No music player is open. Open Sehra DJ on the Mac or PC first.")
        if device:
            want = _norm(device)
            for s in ps:
                if want and (want in _norm(s.get("DeviceName", "")) or want in _norm(self._label(s))):
                    return s
            names = {_norm(s.get("DeviceName", "")): s for s in ps}
            close = difflib.get_close_matches(want, list(names), n=1, cutoff=0.4)
            if close:
                return names[close[0]]
            raise RuntimeError(f"No player called '{device}'. Open now: {', '.join(self._label(s) for s in ps)}")
        playing = [s for s in ps if s.get("NowPlayingItem") and not (s.get("PlayState") or {}).get("IsPaused")]
        if playing:
            return playing[0]
        ps.sort(key=lambda s: s.get("LastActivityDate") or "", reverse=True)
        return ps[0]

    # ---------- library ----------
    def _songs(self, query: str) -> tuple[list[str], str, bool]:
        """(song ids, what was found, shuffle?) for a spoken request like 'arijit singh' or 'tum hi ho'."""
        base = {"Recursive": "true", "Limit": 20, "searchTerm": query}
        found = self._req("GET", "Items", {**base, "IncludeItemTypes": "MusicArtist,MusicAlbum,Playlist,Audio"}) or {}
        items = found.get("Items") or []
        if not items:
            raise RuntimeError(f"Couldn't find '{query}' in your music.")
        want = _norm(query)

        def score(i: dict) -> float:
            name = _norm(i.get("Name", ""))
            s = difflib.SequenceMatcher(None, want, name).ratio()
            if name == want:
                s += 1
            s += {"MusicArtist": 0.3, "Playlist": 0.25, "MusicAlbum": 0.2, "Audio": 0.15}.get(i.get("Type"), 0)
            return s

        best = max(items, key=score)
        kind, name = best.get("Type"), best.get("Name", query)
        if kind == "Audio":
            return [best["Id"]], f"{name}", False
        if kind == "MusicArtist":
            songs = self._req("GET", "Items", {"Recursive": "true", "IncludeItemTypes": "Audio", "ArtistIds": best["Id"],
                                                "SortBy": "Random", "Limit": 100}) or {}
            return [s["Id"] for s in songs.get("Items") or []], f"songs by {name}", True
        songs = self._req("GET", "Items", {"Recursive": "true", "IncludeItemTypes": "Audio", "ParentId": best["Id"],
                                            "SortBy": "ParentIndexNumber,IndexNumber,SortName", "Limit": 200}) or {}
        what = f"the album {name}" if kind == "MusicAlbum" else f"the playlist {name}"
        return [s["Id"] for s in songs.get("Items") or []], what, False

    # ---------- actions ----------
    def play(self, query: str, device: str | None = None, shuffle: bool | None = None) -> str:
        ids, what, shuf = self._songs(query)
        if not ids:
            raise RuntimeError(f"Found {what}, but it has no songs.")
        if shuffle if shuffle is not None else shuf:
            random.shuffle(ids)
        s = self.pick(device)
        self._req("POST", f"Sessions/{s['Id']}/Playing", {"playCommand": "PlayNow", "itemIds": ",".join(ids[:100])})
        return f"Playing {what} on {s.get('DeviceName', 'the player')}."

    def control(self, action: str, device: str | None = None, value: int | None = None) -> str:
        a = _norm(action).replace(" ", "_")
        s = self.pick(device)
        where = s.get("DeviceName", "the player")
        if a in ("set_volume", "volume") and value is not None:
            v = max(0, min(100, int(value)))
            self._req("POST", f"Sessions/{s['Id']}/Command", body={"Name": "SetVolume", "Arguments": {"Volume": str(v)}})
            return f"Volume {v} on {where}."
        if a in PLAYSTATE:
            self._req("POST", f"Sessions/{s['Id']}/Playing/{PLAYSTATE[a]}")
            return f"{action.capitalize()} on {where}."
        if a in GENERAL:
            self._req("POST", f"Sessions/{s['Id']}/Command/{GENERAL[a]}")
            return f"{action.replace('_', ' ').capitalize()} on {where}."
        raise RuntimeError(f"Unknown music action '{action}'.")

    def now_playing(self) -> str:
        ps = self.players()
        if not ps:
            return "No music player is open."
        lines = []
        for s in ps:
            it = s.get("NowPlayingItem")
            if not it:
                lines.append(f"{s.get('DeviceName')}: nothing playing")
                continue
            st = s.get("PlayState") or {}
            artist = ", ".join(it.get("Artists") or []) or it.get("AlbumArtist") or ""
            vol = st.get("VolumeLevel")
            lines.append(f"{s.get('DeviceName')}: {it.get('Name')}" + (f" by {artist}" if artist else "")
                         + (" (paused)" if st.get("IsPaused") else "") + (f", volume {vol}" if vol is not None else ""))
        return "; ".join(lines)

    # ---------- used by the server around "Hey Jarvis" ----------
    def resume_or_pause(self, session_ids: list[str], command: str) -> None:
        """Send Pause or Unpause to these sessions (used around "Hey Jarvis")."""
        for sid in session_ids:
            try:
                self._req("POST", f"Sessions/{sid}/Playing/{command}")
            except Exception as e:  # noqa: BLE001
                log.warning("couldn't %s %s: %s", command.lower(), sid, e)
