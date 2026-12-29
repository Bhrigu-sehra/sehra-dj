# Sehra DJ

A native iPhone music player for a Jellyfin server, written in Swift and SwiftUI.

- Browse playlists, albums, artists and songs, plus search
- One-tap **Shuffle all** and **Continue** on the home screen
- Background audio, lock screen, AirPods and CarPlay Now Playing controls (steering wheel buttons work too)
- Five themes: Dark and Blue, White and Lavender, and three gradients (Aurora, Dusk, Midnight)
- Plays come back to Jellyfin, so play counts and "recently played" stay in sync

## How it gets built

There's no Mac involved. Every push runs `.github/workflows/build.yml` on a GitHub macOS runner: XcodeGen turns `project.yml` into an Xcode project, `xcodebuild` makes an unsigned app, and the workflow publishes `SehraDJ.ipa` plus a SideStore source file (`apps.json`) as a GitHub release.

SideStore signs the app on the phone with a free Apple ID. Setup steps are in [docs/INSTALL.md](docs/INSTALL.md).

SideStore source URL:

```
https://github.com/bhrigu-sehra/sehra-dj/releases/latest/download/apps.json
```

## Layout

| Folder | What's in it |
| --- | --- |
| `SehraDJ/Jellyfin` | The small Jellyfin API client, models and Keychain helper |
| `SehraDJ/Player` | Playback engine (AVQueuePlayer, Now Playing info, remote commands, "Continue" state) |
| `SehraDJ/Theme` | The theme colours |
| `SehraDJ/Views` | All the screens |

## Also in this repo

- [`assistant/`](assistant/README.md): Sehra, the "Hey Sehra" voice assistant that runs on the home server.
