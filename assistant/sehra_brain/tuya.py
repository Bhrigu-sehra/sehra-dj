"""Aziot (Tuya) switches, controlled straight over the home Wi-Fi with tinytuya.

Setup makes a devices.json with `python -m tinytuya wizard` (see the README). Each device there has an
id, a local key and a name. Multi-gang switches have one "switch_N" per gang; give gangs friendly names
in config.toml under [tuya.aliases], for example:

    [tuya.aliases]
    "bedroom light" = "Bedroom Switch:1"
    "bedroom fan"   = "Bedroom Switch:2"
    "phone charger" = "Charger Plug"
"""
from __future__ import annotations

import difflib
import json
import logging
import os
import re
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger("sehra.tuya")


@dataclass
class Target:
    label: str
    device: dict
    switch: int  # data point number, 1 for single switches


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9 ]+", " ", s.lower()).strip()


class Tuya:
    def __init__(self, devices_file: str, aliases: dict[str, str]):
        self.path = Path(os.path.expanduser(devices_file))
        self.aliases = aliases or {}

    # ---------- loading ----------
    def devices(self) -> list[dict]:
        if not self.path.exists():
            raise RuntimeError(
                f"No Tuya device list at {self.path}. Run the Tuya setup step in the Sehra README first."
            )
        devs = json.loads(self.path.read_text())
        ips = self._snapshot_ips()
        for d in devs:
            if not d.get("ip") and d.get("id") in ips:
                d["ip"], d["version"] = ips[d["id"]]
        return [d for d in devs if d.get("key")]

    def _snapshot_ips(self) -> dict[str, tuple[str, str]]:
        snap = self.path.parent / "snapshot.json"
        if not snap.exists():
            return {}
        try:
            data = json.loads(snap.read_text())
            return {d["id"]: (d.get("ip", ""), str(d.get("ver") or d.get("version") or "3.3")) for d in data.get("devices", [])}
        except Exception:
            return {}

    def _switch_points(self, dev: dict) -> list[tuple[int, str]]:
        """[(dp number, code)] for each on/off switch of a device."""
        mapping = dev.get("mapping") or {}
        points = []
        for dp, info in mapping.items():
            code = str(info.get("code", ""))
            if info.get("type") == "Boolean" and (code.startswith("switch") or code in ("led_switch", "switch_led")):
                try:
                    points.append((int(dp), code))
                except ValueError:
                    pass
        return sorted(points) or [(1, "switch_1")]

    def targets(self) -> list[Target]:
        devs = self.devices()
        by_name = {_norm(d.get("name", "")): d for d in devs}
        out: list[Target] = []
        for alias, ref in self.aliases.items():
            name, _, sw = str(ref).partition(":")
            d = by_name.get(_norm(name))
            if d:
                out.append(Target(alias, d, int(sw or 1)))
        for d in devs:
            points = self._switch_points(d)
            if len(points) == 1:
                out.append(Target(d.get("name", d["id"]), d, points[0][0]))
            else:
                for dp, _code in points:
                    out.append(Target(f"{d.get('name', d['id'])} switch {dp}", d, dp))
        return out

    def find(self, name: str) -> Target:
        targets = self.targets()
        want = _norm(name)
        labels = {_norm(t.label): t for t in targets}
        if want in labels:
            return labels[want]
        for key, t in labels.items():  # "bedroom" matches "bedroom light"
            if want and (want in key or key in want):
                return t
        close = difflib.get_close_matches(want, list(labels), n=1, cutoff=0.5)
        if close:
            return labels[close[0]]
        raise RuntimeError(f"I don't know a switch called '{name}'. Known: {', '.join(t.label for t in targets)}")

    # ---------- control ----------
    def _device(self, d: dict):
        import tinytuya

        dev = tinytuya.OutletDevice(
            dev_id=d["id"],
            address=d.get("ip") or "Auto",
            local_key=d["key"],
            version=float(d.get("version") or 3.3),
            connection_timeout=3,
            connection_retry_limit=2,
            connection_retry_delay=1,
        )
        return dev

    def _cloud(self):
        import tinytuya

        cfg = self.path.parent / "tinytuya.json"
        if not cfg.exists():
            return None
        c = json.loads(cfg.read_text())
        return tinytuya.Cloud(apiRegion=c.get("apiRegion"), apiKey=c.get("apiKey"), apiSecret=c.get("apiSecret"),
                              apiDeviceID=c.get("apiDeviceID"), configFile=str(cfg))

    def set(self, name: str, on: bool) -> str:
        t = self.find(name)
        result = None
        try:
            result = self._device(t.device).set_status(on, switch=t.switch)
        except Exception as e:  # network trouble
            result = {"Error": str(e)}
        if isinstance(result, dict) and "Error" in result:
            log.warning("local control of %s failed: %s, trying the Tuya cloud", t.label, result)
            cloud = self._cloud()
            if cloud is None:
                raise RuntimeError(f"Couldn't reach {t.label} on the network: {result.get('Error')}")
            code = dict(self._switch_points(t.device)).get(t.switch, f"switch_{t.switch}")
            r = cloud.sendcommand(t.device["id"], {"commands": [{"code": code, "value": on}]})
            if not (isinstance(r, dict) and r.get("success")):
                raise RuntimeError(f"Couldn't switch {t.label}: {r}")
        return f"{t.label} is now {'on' if on else 'off'}"

    def state(self, name: str) -> str:
        t = self.find(name)
        data = self._device(t.device).status()
        if not isinstance(data, dict) or "dps" not in data:
            raise RuntimeError(f"Couldn't read {t.label}: {data}")
        val = data["dps"].get(str(t.switch))
        return f"{t.label} is {'on' if val else 'off'}"

    def is_on(self, name: str) -> bool | None:
        t = self.find(name)
        data = self._device(t.device).status()
        if isinstance(data, dict) and "dps" in data:
            return bool(data["dps"].get(str(t.switch)))
        return None
