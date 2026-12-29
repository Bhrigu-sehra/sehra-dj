# Sehra DJ for Windows and Mac

The desktop version of Sehra DJ. Same Jellyfin server, same themes and the same queue rules as the iPhone app, laid out for a big window: sidebar on the left, queue and lyrics on the right, player bar along the bottom, and the dial Now Playing screen.

It's a web UI (React + TypeScript) inside [Tauri](https://tauri.app), which turns it into a small native app on each platform.

- Install steps: [INSTALL.md](INSTALL.md)
- Builds: `.github/workflows/desktop.yml` builds the Windows installer and Mac app on every change under `desktop/` and publishes a `desktop-v1.0.N` release (never marked latest, so the iPhone's SideStore source isn't affected).

## Working on it

```bash
cd desktop
npm install
npm run dev          # UI only, in a browser at http://localhost:1420
npx tauri dev        # the real desktop window (needs Rust)
npm run build        # type check and build the UI into dist/
```

## Where things are

- `src/api/jellyfin.ts`: the Jellyfin client, same endpoints as the iOS `JellyfinClient.swift`
- `src/player/player.ts`: audio engine and queue, ported from `Player.swift` ("Next in queue" stays put when you start something new)
- `src/views/`: pages, the shell (sidebar, player bar, queue, lyrics, settings) and Now Playing
- `src/ui/theme.ts`: the five themes with the exact colours from `Theme.swift`
- `src-tauri/`: the native wrapper (window size, icons, permissions)
