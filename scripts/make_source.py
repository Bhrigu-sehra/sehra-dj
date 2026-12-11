"""Writes the SideStore / AltStore source file (apps.json) for one release."""
import json
import os
import sys
from datetime import datetime, timezone

ipa, version, build, repo, notes = sys.argv[1:6]
base = f"https://github.com/{repo}/releases"

source = {
    "name": "Sehra DJ",
    "identifier": "com.sehra.dj.source",
    "subtitle": "Bhrigu's music player for Jellyfin",
    "iconURL": f"{base}/latest/download/icon.png",
    "tintColor": "#7C3AED",
    "apps": [
        {
            "name": "Sehra DJ",
            "bundleIdentifier": "com.sehra.dj",
            "developerName": "Sehra",
            "subtitle": "Music from your Jellyfin server",
            "localizedDescription": "A native iPhone music player for Jellyfin, with background audio, lock screen and CarPlay Now Playing controls.",
            "iconURL": f"{base}/latest/download/icon.png",
            "tintColor": "#7C3AED",
            "category": "entertainment",
            "versions": [
                {
                    "version": version,
                    "buildVersion": build,
                    "date": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "localizedDescription": notes,
                    "downloadURL": f"{base}/download/v{version}/SehraDJ.ipa",
                    "size": os.path.getsize(ipa),
                    "minOSVersion": "17.0",
                }
            ],
            "appPermissions": {
                "entitlements": [],
                "privacy": {
                    "NSLocalNetworkUsageDescription": "Sehra DJ connects to your Jellyfin server on your home network."
                },
            },
        }
    ],
    "news": [],
}
print(json.dumps(source, indent=2))
