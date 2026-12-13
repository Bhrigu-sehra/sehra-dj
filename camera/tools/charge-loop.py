#!/usr/bin/env python3
"""
Charging loop for the Sehra Cam phone with an Aziot (Tuya / Smart Life) smart plug.

Runs on the server every 2 minutes from cron. Reads the phone's battery from Sehra Cam and
switches the plug off at the top level (100%) and back on at the bottom level (40%).
The levels come from the dashboard (Settings > WhatsApp and automations), so you can change
them there without touching this file.

Setup: see camera/SETUP.md, "Charging loop with the Aziot plug".
"""
import json
import os
import sys
import urllib.request

CONFIG = os.path.expanduser("~/.config/sehracam/charge-loop.json")


def load_config():
    try:
        with open(CONFIG) as f:
            return json.load(f)
    except FileNotFoundError:
        sys.exit(f"Missing {CONFIG}. Copy the example from the setup guide and fill it in.")


def phone(cfg, path):
    req = urllib.request.Request(cfg["phone"].rstrip("/") + path, headers={"X-Api-Key": cfg["apiKey"]})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def main():
    cfg = load_config()
    try:
        import tinytuya
    except ImportError:
        sys.exit("tinytuya is missing. Install it with: pip3 install --user tinytuya")

    plug = tinytuya.OutletDevice(cfg["plugId"], cfg["plugIp"], cfg["plugKey"])
    plug.set_version(float(cfg.get("plugVersion", 3.3)))
    plug.set_socketTimeout(5)

    def switch(on):
        plug.turn_on() if on else plug.turn_off()

    try:
        st = phone(cfg, "/api/status")
        settings = phone(cfg, "/api/settings")
    except Exception as e:
        # Phone not answering: make sure it can charge, so a flat battery never strands it.
        print(f"Phone not reachable ({e}); switching the plug on to be safe")
        switch(True)
        return

    level = st.get("battery", -1)
    stop = settings.get("chargeStopAt", 100)
    start = settings.get("chargeStartAt", 40)
    hot = st.get("heatLevel", 0) >= 2

    plug_state = plug.status().get("dps", {}).get("1")
    if level >= stop and plug_state is not False:
        switch(False)
        print(f"Battery {level}% reached {stop}%: plug off")
    elif hot and plug_state is not False and level > start:
        switch(False)
        print(f"Phone is hot ({st.get('temperature')}°C) at {level}%: plug off to cool down")
    elif level <= start and plug_state is not True:
        switch(True)
        print(f"Battery {level}% down to {start}%: plug on")
    else:
        print(f"Battery {level}%, plug {'on' if plug_state else 'off'}: nothing to do")


if __name__ == "__main__":
    main()
