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
import time
from dataclasses import dataclass, field
from pathlib import Path

log = logging.getLogger("sehra.tuya")


@dataclass
class Target:
    label: str
    device: dict
    switch: int  # data point number, 1 for single switches
    aka: list[str] = field(default_factory=list)  # other names that also mean this switch

    def describe(self) -> str:
        return f"{self.label} ({self.aka[0]})" if self.aka else self.label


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

    # ---------- names you gave each switch in the Smart Life app ----------
    def _names_file(self) -> Path:
        return self.path.parent / "switch_names.json"

    def gang_names(self, devs: list[dict], refresh: bool = False) -> dict[str, dict[str, str]]:
        """{device id: {"1": "Fan", "2": "Light"}} from the Smart Life app, cached for a day.
        Needs the Tuya cloud only to refresh; the cached names keep working after the trial ends."""
        f = self._names_file()
        cache: dict = {}
        if f.exists():
            try:
                cache = json.loads(f.read_text())
            except Exception:
                cache = {}
        multi = [d for d in devs if len(self._switch_points(d)) > 1]
        stale = refresh or time.time() - float(cache.get("_fetched", 0)) > 86400
        if multi and (stale or any(d["id"] not in cache.get("names", {}) for d in multi)):
            cloud = None
            try:
                cloud = self._cloud()
            except Exception as e:  # noqa: BLE001
                log.warning("Tuya cloud unavailable for switch names: %s", e)
            if cloud is not None:
                names = dict(cache.get("names", {}))
                for d in multi:
                    got = self._fetch_names(cloud, d)
                    if got:
                        names[d["id"]] = got
                cache = {"_fetched": time.time(), "names": names}
                try:
                    f.write_text(json.dumps(cache, indent=2))
                except OSError:
                    pass
        return cache.get("names", {})

    def _fetch_names(self, cloud, d: dict) -> dict[str, str]:
        codes = {code: str(dp) for dp, code in self._switch_points(d)}
        try:
            r = cloud.cloudrequest(f"/v1.0/devices/{d['id']}/multiple-names")
        except Exception as e:  # noqa: BLE001
            log.warning("couldn't fetch switch names for %s: %s", d.get("name"), e)
            return {}
        res = r.get("result") if isinstance(r, dict) else None
        out: dict[str, str] = {}
        items = res if isinstance(res, list) else (
            [{"identifier": k, "name": v} for k, v in res.items()] if isinstance(res, dict) else [])
        for it in items:
            if not isinstance(it, dict):
                continue
            ident = str(it.get("identifier") or it.get("code") or it.get("dp_code") or "")
            name = str(it.get("name") or it.get("value") or "").strip()
            dp = codes.get(ident) or (ident if ident.isdigit() else None)
            if not dp:
                m = re.search(r"(\d+)$", ident)
                dp = m.group(1) if m else None
            if dp and name:
                out[dp] = name
        if not out:
            log.info("no switch names for %s (cloud said: %s)", d.get("name"), str(r)[:200])
        return out

    def targets(self) -> list[Target]:
        devs = self.devices()
        try:
            gangs = self.gang_names(devs)
        except Exception as e:  # noqa: BLE001
            log.warning("switch names unavailable: %s", e)
            gangs = {}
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
                dev_name = d.get("name", d["id"])
                for dp, _code in points:
                    gang = gangs.get(d["id"], {}).get(str(dp))
                    if gang:
                        out.append(Target(gang, d, dp, [f"{dev_name} switch {dp}", f"{dev_name} {gang}"]))
                    else:
                        out.append(Target(f"{dev_name} switch {dp}", d, dp))
        return out

    def find(self, name: str) -> Target:
        targets = self.targets()
        want = _norm(name)
        labels = {_norm(t.label): t for t in targets}
        for t in targets:
            for a in t.aka:
                labels.setdefault(_norm(a), t)
        if want in labels:
            return labels[want]
        for key, t in labels.items():  # "bedroom" matches "bedroom light"
            if want and (want in key or key in want):
                return t
        close = difflib.get_close_matches(want, list(labels), n=1, cutoff=0.5)
        if close:
            return labels[close[0]]
        raise RuntimeError(f"I don't know a switch called '{name}'. Known: {', '.join(t.describe() for t in targets)}")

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


if __name__ == "__main__":  # python -m sehra_brain.tuya  -> list switches, fetching names from Smart Life
    import sys

    from .config import load

    logging.basicConfig(level=logging.INFO, format="%(message)s")
    cfg = load()
    t = Tuya(cfg["tuya"]["devices_file"], cfg["tuya"].get("aliases") or {})
    if "--refresh" in sys.argv:
        t.gang_names(t.devices(), refresh=True)
    for tg in t.targets():
        print(tg.describe())
