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
import time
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


_SOUNDS = [("ph", "f"), ("ck", "k"), ("q", "k"), ("c", "k"), ("w", "v"), ("z", "j"), ("y", "i"),
           ("ee", "i"), ("oo", "u"), ("au", "o"), ("ou", "o"), ("aa", "a"), ("ae", "e")]


def _sound(s: str) -> str:
    """A rough 'sounds like' key, so 'Karan Ojla' meets 'Karan Aujla' and 'Falling' meets 'Fallin'."""
    words = []
    for w in _norm(s).split():
        w = re.sub(r"ing$", "in", w)
        for a, b in _SOUNDS:
            w = w.replace(a, b)
        w = re.sub(r"([bdgkpt])h", r"\1", w)
        w = re.sub(r"(.)\1+", r"\1", w)
        words.append(w)
    return " ".join(words)


class Music:
    def __init__(self, url: str, api_key: str, timeout: float = 5.0, user: str = ""):
        self.url = (url or "").rstrip("/")
        self.key = api_key or ""
        self.timeout = timeout
        self.user_name = user or ""
        self._user_id: str | None = None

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
    # Whisper hears names the way they sound ("karan ojla", "falling apart"), and Jellyfin's own
    # search only finds names that contain the exact words. So Sehra keeps a small list of every
    # artist, album, playlist and song name (refreshed every 10 minutes) and matches by sound.
    _INDEX: dict[str, tuple[float, list[dict]]] = {}
    INDEX_TTL = 600

    def _index(self) -> list[dict]:
        now = time.time()
        cached = Music._INDEX.get(self.url)
        if cached and now - cached[0] < self.INDEX_TTL:
            return cached[1]
        try:
            items = self._fetch_index()
        except Exception:
            if cached:
                return cached[1]
            raise
        Music._INDEX[self.url] = (now, items)
        return items

    def _fetch_index(self) -> list[dict]:
        old, self.timeout = self.timeout, max(self.timeout, 15.0)
        try:
            out = []
            artists = self._req("GET", "Artists", {"Recursive": "true", "Limit": 20000}) or {}
            for a in artists.get("Items") or []:
                out.append({"Id": a["Id"], "Type": "MusicArtist", "Name": a.get("Name", ""), "Artists": []})
            rest = self._req("GET", "Items", {"Recursive": "true", "Limit": 50000,
                                               "IncludeItemTypes": "MusicAlbum,Playlist,Audio",
                                               "Fields": "Artists", "EnableImages": "false",
                                               "EnableUserData": "false"}) or {}
            for i in rest.get("Items") or []:
                arts = list(i.get("Artists") or []) or ([i["AlbumArtist"]] if i.get("AlbumArtist") else [])
                out.append({"Id": i["Id"], "Type": i.get("Type"), "Name": i.get("Name", ""), "Artists": arts})
            for i in out:
                i["k"] = _sound(i["Name"])
                i["ak"] = [_sound(a) for a in i["Artists"]]
            log.info("music index: %d names", len(out))
            return out
        finally:
            self.timeout = old

    def _match(self, query: str, types: tuple[str, ...]) -> tuple[dict | None, float, list[dict]]:
        """Best item for a spoken request, its score (0 to about 1.3), and the runners-up."""
        q = _norm(query)
        title, artist = q, ""
        m = re.match(r"^(.*?)\s+by\s+(.+)$", q)
        if m:
            title, artist = m.group(1), m.group(2)
        qk, tk, ak = _sound(q), _sound(title), _sound(artist)

        def sim(a: str, b: str) -> float:
            if not a or not b:
                return 0.0
            r = difflib.SequenceMatcher(None, a, b).ratio()
            if len(a) >= 4 and len(b) >= 4 and (a in b or b in a):
                r = max(r, 0.85)
            return r

        scored = []
        for i in self._index():
            if i["Type"] not in types:
                continue
            name, arts = i["k"], i["ak"]
            if artist:
                if i["Type"] == "MusicArtist":
                    s = sim(qk, name) * 0.8
                else:
                    best_a = max((sim(ak, a) for a in arts), default=0.0)
                    s = 0.65 * sim(tk, name) + 0.35 * best_a
                    s = max(s, sim(qk, name))
            else:
                s = sim(qk, name)
                for a in arts:
                    s = max(s, sim(qk, f"{name} {a}"), sim(qk, f"{a} {name}"))
            if name == qk or name == tk:
                s += 0.3
            s += {"MusicArtist": 0.06, "Playlist": 0.05, "MusicAlbum": 0.04, "Audio": 0.03}.get(i["Type"], 0)
            scored.append((s, i))
        scored.sort(key=lambda x: x[0], reverse=True)
        if not scored:
            return None, 0.0, []
        return scored[0][1], scored[0][0], [i for _, i in scored[1:4]]

    def _find_artist(self, name: str) -> dict | None:
        best, score, _ = self._match(name, ("MusicArtist",))
        return best if best and score >= 0.6 else None

    def _songs(self, query: str) -> tuple[list[str], str, bool]:
        """(song ids, what was found, shuffle?) for a spoken request like 'arijit singh' or 'tum hi ho'."""
        best, score, others = self._match(query, ("MusicArtist", "MusicAlbum", "Playlist", "Audio"))
        log.info("music match %r -> %r (%s) %.2f", query, best and best.get("Name"), best and best.get("Type"), score)
        if not best or score < 0.6:
            near = ", ".join(f"{i['Name']}" + (f" by {i['Artists'][0]}" if i["Artists"] else "")
                             for i in ([best] if best else []) + others)
            raise RuntimeError(f"Couldn't find '{query}' in your music." + (f" Closest: {near}." if near else ""))
        kind, name = best.get("Type"), best.get("Name", query)
        if kind == "Audio":
            by = f" by {best['Artists'][0]}" if best["Artists"] else ""
            return [best["Id"]], f"{name}{by}", False
        if kind == "MusicArtist":
            songs = self._req("GET", "Items", {"Recursive": "true", "IncludeItemTypes": "Audio", "ArtistIds": best["Id"],
                                                "SortBy": "Random", "Limit": 100}) or {}
            return [s["Id"] for s in songs.get("Items") or []], f"songs by {name}", True
        songs = self._req("GET", "Items", {"Recursive": "true", "IncludeItemTypes": "Audio", "ParentId": best["Id"],
                                            "SortBy": "ParentIndexNumber,IndexNumber,SortName", "Limit": 200}) or {}
        what = f"the album {name}" if kind == "MusicAlbum" else f"the playlist {name}"
        return [s["Id"] for s in songs.get("Items") or []], what, False

    def user_id(self) -> str:
        """Whose play counts and favourites to use: [jellyfin] user, or the only/first admin user."""
        if self._user_id:
            return self._user_id
        users = self._req("GET", "Users") or []
        if not users:
            raise RuntimeError("Jellyfin has no users.")
        pick = None
        if self.user_name:
            pick = next((u for u in users if _norm(u.get("Name", "")) == _norm(self.user_name)), None)
        if pick is None:
            admins = [u for u in users if (u.get("Policy") or {}).get("IsAdministrator")]
            pick = (admins or users)[0]
        self._user_id = pick["Id"]
        return self._user_id

    LISTS = {
        "most_played": ({"SortBy": "PlayCount,SortName", "SortOrder": "Descending", "Filters": "IsPlayed"}, "your most played songs"),
        "recently_played": ({"SortBy": "DatePlayed", "SortOrder": "Descending", "Filters": "IsPlayed"}, "your recently played songs"),
        "favourites": ({"SortBy": "Random", "Filters": "IsFavorite"}, "your favourite songs"),
        "recently_added": ({"SortBy": "DateCreated", "SortOrder": "Descending"}, "recently added songs"),
        "random": ({"SortBy": "Random"}, "a random mix"),
        "never_played": ({"SortBy": "Random", "Filters": "IsUnplayed"}, "songs you haven't played yet"),
    }

    def play_list(self, kind: str, artist: str | None = None, device: str | None = None,
                  limit: int = 50, shuffle: bool = False) -> str:
        key = _norm(kind).replace(" ", "_").replace("favorites", "favourites")
        if key not in self.LISTS:
            raise RuntimeError(f"Unknown list '{kind}'. Use one of: {', '.join(self.LISTS)}")
        q, what = self.LISTS[key]
        query = {"Recursive": "true", "IncludeItemTypes": "Audio", "userId": self.user_id(),
                 "Limit": max(1, min(int(limit or 50), 200)), **q}
        if artist:
            a = self._find_artist(artist)
            if not a:
                raise RuntimeError(f"Couldn't find the artist '{artist}'.")
            query["ArtistIds"] = a["Id"]
            what += f" by {a['Name']}"
        ids = [i["Id"] for i in (self._req("GET", "Items", query) or {}).get("Items") or []]
        if not ids:
            raise RuntimeError(f"There are no {what.replace('your ', '')} yet.")
        if shuffle:
            random.shuffle(ids)
        s = self.pick(device)
        self._req("POST", f"Sessions/{s['Id']}/Playing", {"playCommand": "PlayNow", "itemIds": ",".join(ids[:100])})
        return f"Playing {what} on {s.get('DeviceName', 'the player')}."

    def top(self, kind: str = "most_played", artist: str | None = None, limit: int = 5) -> str:
        """Names only, for questions like "what are my most played songs?"."""
        key = _norm(kind).replace(" ", "_").replace("favorites", "favourites")
        q, what = self.LISTS.get(key, self.LISTS["most_played"])
        query = {"Recursive": "true", "IncludeItemTypes": "Audio", "userId": self.user_id(), "Limit": max(1, min(limit, 20)), **q}
        if artist:
            a = self._find_artist(artist)
            if a:
                query["ArtistIds"] = a["Id"]
        items = (self._req("GET", "Items", {**query, "Fields": "UserData"}) or {}).get("Items") or []
        if not items:
            return f"No {what.replace('your ', '')} yet."
        return "; ".join(f"{i.get('Name')} by {', '.join(i.get('Artists') or []) or 'unknown'}"
                         + (f" ({(i.get('UserData') or {}).get('PlayCount')} plays)" if key == "most_played" else "")
                         for i in items)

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
