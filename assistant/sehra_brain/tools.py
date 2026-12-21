"""The tools Claude can use, served as an MCP server over stdio.

Claude Code starts this file for every request (see brain.py). Keep each tool small and make its
answer a short sentence Claude can repeat out loud.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import time
import urllib.request
from pathlib import Path

try:  # mcp 2.x
    from mcp.server.mcpserver import MCPServer as FastMCP
except ImportError:  # mcp 1.x
    from mcp.server.fastmcp import FastMCP

from . import config
from .camera import Camera
from .music import Music
from .tuya import Tuya

cfg = config.load()
mcp = FastMCP("sehra")


def _api(path: str, body: dict) -> dict:
    """Talk to the running Sehra service (for things that outlive this process, like timers)."""
    req = urllib.request.Request(
        cfg.base_url + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "X-Token": cfg["server"]["token"]},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read().decode() or "{}")


def _err(e: Exception) -> str:
    return f"Failed: {e}"


# ---------------- lights and switches ----------------
def _tuya() -> Tuya:
    t = cfg["tuya"]
    return Tuya(t["devices_file"], t.get("aliases", {}))


@mcp.tool()
def list_switches() -> str:
    """List the smart lights, switches and plugs Sehra can control (Aziot / Tuya)."""
    try:
        return ", ".join(t.describe() for t in _tuya().targets()) or "No switches set up yet."
    except Exception as e:
        return _err(e)


@mcp.tool()
def set_switch(name: str, on: bool) -> str:
    """Turn a light, switch or plug on or off. `name` is its friendly name, e.g. "bedroom light"."""
    try:
        return _tuya().set(name, on)
    except Exception as e:
        return _err(e)


@mcp.tool()
def switch_state(name: str) -> str:
    """Say whether a light, switch or plug is currently on or off."""
    try:
        return _tuya().state(name)
    except Exception as e:
        return _err(e)


# ---------------- server ----------------
def _temp() -> str:
    best = None
    for zone in Path("/sys/class/thermal").glob("thermal_zone*"):
        try:
            kind = (zone / "type").read_text().strip()
            t = int((zone / "temp").read_text()) / 1000
            if kind in ("x86_pkg_temp", "coretemp", "acpitz") or best is None:
                best = t if best is None or kind == "x86_pkg_temp" else max(best, t)
        except Exception:
            continue
    return f"{best:.0f} °C" if best is not None else "unknown"


@mcp.tool()
def server_status() -> str:
    """Health of the home server (taikhana): disk space, memory, CPU load, temperature, uptime and running apps."""
    parts = []
    for disk in cfg["server_tools"]["disks"]:
        try:
            u = shutil.disk_usage(disk)
            parts.append(f"disk {disk}: {u.free / 1e9:.0f} GB free of {u.total / 1e9:.0f} GB")
        except Exception:
            pass
    try:
        mem = dict(line.split(":", 1) for line in Path("/proc/meminfo").read_text().splitlines())
        total = int(mem["MemTotal"].split()[0]) / 1e6
        avail = int(mem["MemAvailable"].split()[0]) / 1e6
        parts.append(f"memory: {total - avail:.1f} of {total:.1f} GB used")
    except Exception:
        pass
    try:
        load1 = os.getloadavg()[0]
        parts.append(f"load: {load1:.1f} on {os.cpu_count()} cores")
    except Exception:
        pass
    parts.append(f"CPU temperature: {_temp()}")
    try:
        up = float(Path("/proc/uptime").read_text().split()[0])
        parts.append(f"up {int(up // 86400)} days {int(up % 86400 // 3600)} hours")
    except Exception:
        pass
    parts.append(_containers())
    return "; ".join(parts)


def _containers() -> str:
    docker = cfg["server_tools"]["docker_command"].split()
    try:
        out = subprocess.run(docker + ["ps", "--format", "{{.Names}}: {{.Status}}"],
                             capture_output=True, text=True, timeout=10)
        if out.returncode != 0:
            return f"apps: couldn't ask Docker ({out.stderr.strip()[:120]})"
        lines = out.stdout.strip().splitlines()
        return "running apps: " + (", ".join(lines) if lines else "none")
    except Exception as e:
        return f"apps: couldn't ask Docker ({e})"


@mcp.tool()
def restart_app(name: str) -> str:
    """Restart one of the server's apps (a Docker container). Only apps on the allowed list can be restarted."""
    allowed = {a.lower(): a for a in cfg["server_tools"]["restartable"]}
    key = name.lower().strip()
    match = allowed.get(key) or next((v for k, v in allowed.items() if key in k or k in key), None)
    if not match:
        return f"I'm not allowed to restart '{name}'. Allowed: {', '.join(allowed.values()) or 'none'}."
    docker = cfg["server_tools"]["docker_command"].split()
    out = subprocess.run(docker + ["restart", match], capture_output=True, text=True, timeout=120)
    if out.returncode != 0:
        return _err(RuntimeError(out.stderr.strip()[:200]))
    return f"Restarted {match}."


# ---------------- music (Sehra DJ on the Mac or PC, through Jellyfin) ----------------
def _music() -> Music:
    j = cfg["jellyfin"]
    return Music(j["url"], j["api_key"], user=j.get("user", ""))


@mcp.tool()
def music_play(query: str, device: str | None = None, shuffle: bool | None = None) -> str:
    """Play music from the home Jellyfin library on Sehra DJ (open on the Mac or the Windows PC).

    query: an artist, song, album or playlist, as said ("arijit singh", "tum hi ho", "punjabi hits").
      For a song by someone, use "<song> by <artist>". Spelling can be rough: names are matched by sound.
      If it isn't found, the reply lists the closest names; offer those instead of giving up.
    device: "Mac" or "Windows PC" if they said where; leave empty to use the one playing or used last.
    shuffle: true to shuffle. Artists are shuffled anyway.
    """
    try:
        return _music().play(query, device, shuffle)
    except Exception as e:
        return _err(e)


@mcp.tool()
def music_play_list(kind: str, artist: str | None = None, device: str | None = None,
                    limit: int = 50, shuffle: bool = False) -> str:
    """Play a list from the user's own listening history on Sehra DJ.

    kind: most_played, recently_played, favourites, recently_added, random, never_played.
    artist: limit it to one artist ("my most played Arijit songs"). device: "Mac" or "Windows PC" if said.
    """
    try:
        return _music().play_list(kind, artist, device, limit, shuffle)
    except Exception as e:
        return _err(e)


@mcp.tool()
def music_top(kind: str = "most_played", artist: str | None = None, limit: int = 5) -> str:
    """Say (not play) songs from the listening history: most_played (with play counts), recently_played,
    favourites, recently_added. For "what are my top songs?" or "what did I listen to last?"."""
    try:
        return _music().top(kind, artist, limit)
    except Exception as e:
        return _err(e)


@mcp.tool()
def music_control(action: str, device: str | None = None, value: int | None = None) -> str:
    """Control the music playing on Sehra DJ.

    action: pause, resume, next, previous, stop, volume_up, volume_down, mute, unmute, or set_volume
    (with value 0 to 100). device: "Mac" or "Windows PC" if they said; otherwise the one playing.
    """
    try:
        return _music().control(action, device, value)
    except Exception as e:
        return _err(e)


@mcp.tool()
def now_playing() -> str:
    """What's playing on each open Sehra DJ (song, artist, paused or not, volume)."""
    try:
        return _music().now_playing()
    except Exception as e:
        return _err(e)


# ---------------- camera ----------------
def _cam() -> Camera:
    return Camera(cfg["camera"]["url"], cfg["camera"]["api_key"])


@mcp.tool()
def camera_status() -> str:
    """Status of the Sehra Cam security camera: on or off, recording, secure mode, last motion, phone battery and temperature."""
    try:
        return _cam().summary()
    except Exception as e:
        return _err(e)


@mcp.tool()
def camera_control(action: str, minutes: int | None = None, mode: str | None = None) -> str:
    """Control the Sehra Cam camera.

    action is one of:
      pause, resume            stop or restart the camera completely
      record (+ minutes)       record a clip now for that many minutes (default 5)
      stoprecord               stop the current recording
      mode (+ mode)            when to record: "off", "motion" or "continuous"
      secure_on, secure_off    secure mode: WhatsApp alerts on motion while you're away
      switch                   swap front and back camera
      torch_on, torch_off      the phone's flashlight
    """
    try:
        cam = _cam()
        a = action.lower().strip()
        if a in ("secure_on", "secure_off"):
            r = cam.action("secure", on=1 if a == "secure_on" else 0)
        elif a in ("torch_on", "torch_off"):
            r = cam.action("torch", on=1 if a == "torch_on" else 0)
        elif a == "record":
            r = cam.action("record", minutes=minutes or 5)
        elif a == "mode":
            r = cam.action("mode", mode=mode or "motion")
        elif a in ("pause", "resume", "stoprecord", "switch", "rotate"):
            r = cam.action(a)
        else:
            return f"Unknown camera action '{action}'."
        return str(r.get("text") or r.get("message") or "Done.")
    except Exception as e:
        return _err(e)


# ---------------- timers, reminders and announcements ----------------
@mcp.tool()
def set_reminder(minutes: float, message: str) -> str:
    """Set a timer or reminder. After `minutes`, Sehra says `message` out loud on the phone."""
    try:
        r = _api("/api/reminders", {"in_seconds": max(1, minutes * 60), "text": message})
        return r.get("text", "Reminder set.")
    except Exception as e:
        return _err(e)


@mcp.tool()
def list_reminders() -> str:
    """List the timers and reminders that are still waiting."""
    try:
        items = _api("/api/reminders/list", {}).get("items", [])
    except Exception as e:
        return _err(e)
    if not items:
        return "No reminders."
    now = time.time()
    return "; ".join(f"#{i['id']} in {max(0, int((i['at'] - now) // 60))} min: {i['text']}" for i in items)


@mcp.tool()
def cancel_reminder(reminder_id: int) -> str:
    """Cancel a timer or reminder by its number (from list_reminders)."""
    try:
        return _api("/api/reminders/cancel", {"id": reminder_id}).get("text", "Cancelled.")
    except Exception as e:
        return _err(e)


# ---------------- memory ----------------
def _notes() -> Path:
    return cfg.home_dir / "notes.md"


@mcp.tool()
def remember(note: str) -> str:
    """Save something to remember long term (preferences, facts about the house and family)."""
    p = _notes()
    with open(p, "a") as f:
        f.write(f"- {note.strip()}\n")
    return "Okay, I'll remember that."


@mcp.tool()
def forget(text: str) -> str:
    """Delete remembered notes that contain `text`."""
    p = _notes()
    lines = p.read_text().splitlines(keepends=True) if p.exists() else []
    keep = [l for l in lines if not (l.startswith("- ") and text.lower() in l.lower())]
    p.write_text("".join(keep))
    removed = len(lines) - len(keep)
    return f"Forgot {removed} note{'s' if removed != 1 else ''}." if removed else "I didn't have a note like that."


if __name__ == "__main__":
    mcp.run()
