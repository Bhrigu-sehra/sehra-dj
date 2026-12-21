# Sehra, the home voice assistant

Say "Hey Sehra" near the camera phone and ask for something: switch a light, check on the server,
arm the camera, set a reminder. Sehra answers out loud.

The phone only listens and speaks (it's the Voice switch inside Sehra Cam). Everything else runs on
the home server:

```
 Poco X2 (Sehra Cam, Voice on)            taikhana (the NAS)
 ┌────────────────────────┐   mic audio   ┌──────────────────────────────────────────────┐
 │ streams the mic        │ ────────────▶ │ 1. hears "Hey Sehra"   (tiny Whisper model)   │
 │ beeps when it wakes    │               │ 2. speech to text      (Whisper "small")      │
 │ plays the reply        │ ◀──────────── │ 3. Claude Code, headless, with Sehra's tools  │
 └────────────────────────┘  spoken reply │ 4. text to speech      (Piper)                │
                                          └──────────────────────────────────────────────┘
```

Claude runs as `claude -p` (Claude Code without the chat window) inside a folder that holds
`CLAUDE.md` (who Sehra is and how to talk) and `notes.md` (things you asked it to remember). It can
only act through Sehra's own tools, listed in `sehra_brain/tools.py`:

| Tool | Example |
| --- | --- |
| Lights, fans, plugs (Aziot / Tuya) | "Bedroom light off", "Is the fan on?" |
| Server | "How's the server?", "Restart Jellyfin" |
| Camera | "Is the camera recording?", "I'm leaving, arm the camera" |
| Reminders and timers | "Remind me in 20 minutes to check the oven" |
| Memory | "Remember that the WiFi password is on the fridge" |

A follow-up within 5 minutes continues the same conversation, so "turn it off again" works.

## Install on the server

SSH in (`ssh bhrigu@taikhana`) and run:

```bash
git clone https://github.com/bhrigu-sehra/sehra-dj.git ~/sehra-dj
cd ~/sehra-dj/assistant
./install.sh
```

It asks for your password for `sudo`, installs everything, downloads the speech models (about
600 MB), and starts Sehra as a background service. At the end it prints your **token**; keep it handy.

To update later: `cd ~/sehra-dj && git pull && assistant/install.sh`.

### Log Claude Code in to your Claude plan

Sehra uses your Claude plan, so it costs nothing extra. Its requests count toward the same usage
limits as your normal Claude use.

```bash
claude
```

Type `/login`, pick your Claude account, and open the link it shows in your laptop's browser. Once it
says you're logged in, type `/exit`. That's it: Sehra uses the same login.

(If you'd rather use an API key later, put `ANTHROPIC_API_KEY=...` in
`~/.config/sehra/env` and add `EnvironmentFile=%h/.config/sehra/env` to the service file.)

## Try it from your laptop

The test page lets you type to Sehra, or talk to it with your laptop's mic, before the phone is set up.

Browsers only allow the mic on `localhost`, so open an SSH tunnel first, from your laptop:

```bash
ssh -L 8765:localhost:8765 bhrigu@taikhana
```

Leave that window open, then open **http://localhost:8765** in Chrome, paste your token, and try:

- Type "how's the server doing?" and press Ask.
- Click **Connect mic**, then hold **Hold to talk** while you speak.
- Tick **Hands-free**, connect again, and say "Hey Sehra, what time is it?"

For typing only, http://taikhana:8765 works without the tunnel.

## Connect the Aziot switches

Aziot devices run on Tuya, so Sehra controls them straight over your Wi-Fi. That needs each
device's "local key", which you get once from Tuya's developer site. About 10 minutes:

1. Make sure your switches show up in the **Smart Life** app (Aziot devices work in it; add them
   there if they're only in the Aziot app).
2. Go to [platform.tuya.com](https://platform.tuya.com), sign up (free), and open
   **Cloud > Development > Create Cloud Project**. Pick any name, industry "Smart Home",
   development method "Smart Home", and data center **India**.
3. On the project page, copy the **Access ID** and **Access Secret**.
4. Open **Devices > Link App Account > Add App Account**. In Smart Life, go to **Me**, tap the scan
   icon at the top, and scan the QR code. Your devices now appear in the list.
5. Back on the server, run the wizard:

   ```bash
   cd ~/.local/share/sehra/tuya
   ~/sehra-dj/assistant/.venv/bin/python -m tinytuya wizard
   ```

   Paste the Access ID and Secret, type `in` for the region, paste any one device ID from the
   Tuya site when asked, and answer **Y** to the questions. It writes `devices.json` and finds each
   device's address on your network.

6. Give the gangs of multi-switch boards friendly names in `~/.config/sehra/config.toml`:

   ```toml
   [tuya.aliases]
   "bedroom light" = "Bedroom Switch:1"
   "bedroom fan" = "Bedroom Switch:2"
   ```

   Single switches and plugs already work by the name they have in Smart Life.

7. `systemctl --user restart sehra-brain`, then ask "Sehra, list my switches".

If a switch is ever reset or re-paired in the app, its key changes: just run the wizard again.

## Connect the camera

In the Sehra Cam dashboard, open **Settings > WhatsApp and automations** and copy the API key. Then
in `~/.config/sehra/config.toml`:

```toml
[camera]
url = "http://<phone ip>:8080"
api_key = "<the key>"
```

## Turn on Voice on the phone

In the Sehra Cam dashboard, turn on **Voice**, set the server to `ws://taikhana:8765` (or the
server's IP, `ws://192.168.29.105:8765`) and paste the token. The phone beeps when it hears
"Hey Sehra".

## Settings worth knowing

All in `~/.config/sehra/config.toml`. Restart after changes: `systemctl --user restart sehra-brain`.

| Setting | What it does |
| --- | --- |
| `[claude] model` | `haiku` (fast, the default) or `sonnet` (smarter, slower) |
| `[stt] model` | `small` by default. `base` is faster, `medium` understands more but is slow on an i3 |
| `[tts] voice` | Any [Piper voice](https://huggingface.co/rhasspy/piper-voices), downloaded on first use |
| `[wake] engine` | `openwakeword` (default): a small model listens for `openwakeword_model`, near instant. `whisper`: listens for "Sehra" instead, slower and wakes up to the TV more often |
| `[wake] openwakeword_model` | `hey_jarvis` (default), `alexa`, `hey_mycroft`, `hey_rhasspy`, or a path to your own `.onnx` |
| `[wake] openwakeword_patience` | 2 by default: frames in a row (80 ms each) above the threshold before it wakes. Raise to 3 if music wakes it |
| `[wake] listen_after_question` | true by default: when the reply ends with a question, the mic opens again (with a beep) for your answer, no wake word needed |
| `[wake] openwakeword_threshold` | 0.5 by default. Raise to 0.6 or 0.7 if it wakes by mistake, lower if it misses you |
| `[wake] words` | With the whisper engine: spellings that count as "Sehra" |
| `[jellyfin] api_key` | Music by voice on Sehra DJ (Mac, Windows). Create it in Jellyfin: Dashboard > API Keys. `pause_on_wake` pauses the music while you talk |
| `[claude] allow_web` | `true` (default) lets Claude search the web for general questions |
| `[claude] keep_warm` | `true` (default) keeps Claude Code running between questions so answers start sooner |
| `[stt] beam_size` | 1 (default, fastest). Higher can be a little more accurate but slower |
| `[server_tools] restartable` | Apps Sehra may restart |
| `[claude] allow_shell` | Lets Claude run any command on the server. Powerful but risky, off by default |

Sehra's personality and house facts live in `~/.local/share/sehra/home/CLAUDE.md`. Edit it freely;
it's read on every request.

## For other apps: the API

Every call needs the token, as an `X-Token` header or `?token=` in the URL. Port 8765.

| Call | What it does |
| --- | --- |
| `POST /api/ask` `{"text": "...", "speak_on": "all"}` | Ask Sehra. Returns `{"text": reply}`; `speak_on` also says it on the phone |
| `POST /api/say` `{"text": "Dinner is ready"}` | Make the phone say something (great for n8n) |
| `GET /api/tts?text=...` | A WAV file of any text |
| `GET /api/health` | What's connected and what it's doing |

### Phone protocol

`ws://<server>:8765/stream?token=<token>&device=<name>`

- Phone to server: binary frames of raw 16 kHz mono 16-bit little-endian PCM, 80 ms each
  (2560 bytes); text `{"type":"hello"}` once, `{"type":"played"}` after each reply finishes.
- Mute: `GET /api/mute` gives `{muted}`, `POST /api/mute {"on": true|false}` mutes or unmutes. While
  muted the NAS throws the phone's audio away unheard, tells phones `{"type":"mute","on":bool}`, and
  sends a `mute` `{muted}` event on `/api/events`. Saying "Hey Jarvis, stop listening" also mutes.
  It stays muted across restarts. Reminders and announcements still play.
- Dashboard live events: `GET /api/events?token=..` (Server-Sent Events, use `EventSource`). Sends
  `hello` `{state, devices, last_id}` on connect, then `state` `{device, phase, state}` the moment Sehra
  starts listening, thinking, speaking or goes idle, and `item` for each new conversation line (same
  shape as `/api/history` items).
- Server to phone: `{"type":"wake"}` (beep), `{"type":"thinking"}`, `{"type":"heard","text"}`,
  `{"type":"reply","text"}` followed by one binary WAV frame to play, `{"type":"error","text"}`,
  `{"type":"idle"}`, `{"type":"ping"}`.
- Stop: the phone sends `{"type":"stop"}` (Sehra Cam: the power button) to end the conversation at
  once: listening stops, a reply still being worked on is dropped, the follow-up context is forgotten,
  and the server answers `{"type":"stop"}` so the phone stops any reply that is playing. Saying "never
  mind", "that's all", "bas" or "rehne do" does the same, and so does `POST /api/stop {"device"?}`.
- When a reply ends with a question, the server sends `{"type":"wake"}` again after `played`, so you can
  answer without the wake word (`[wake] listen_after_question`).
- Wake word clips (to retrain on your voice): with `[wake] save_clips = true` (the default), each wake
  saves about 2.5 s to `<data_dir>/wake_clips/hits`, and near misses go to `near`. Saying "Hey Sofia,
  record my wake word" (or `POST /api/clips {"action":"record","seconds":60}`) records a minute of you
  repeating it into `mine`. `GET /api/clips` shows counts, `POST /api/clips {"action":"delete"}` deletes
  them all. The newest `clips_max` (500) of each kind are kept, and nothing leaves the NAS.
- Add `&ptt=1` for push to talk: send `{"type":"ptt","on":true}` and `{"type":"ptt","on":false}`
  around the speech instead of saying the wake word.

## Troubleshooting

- **Logs:** `journalctl --user -u sehra-brain -f`. Every heard sentence and Claude's timing is logged.
- **"Claude Code gave no answer" or a login error:** run `claude` once by hand and `/login` again.
- **Server tool says it couldn't ask Docker:** add yourself to the docker group,
  `sudo usermod -aG docker $USER`, log out and back in, then restart Sehra.
- **It wakes up to the TV:** use the openwakeword engine, or raise `openwakeword_threshold`.
- **Replies are slow:** set `[stt] model = "base"`, and keep `[claude] model = "haiku"`.
