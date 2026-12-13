# Sehra Cam setup

Sehra Cam turns the old Poco X2 into a security camera for the home server. Once it's set up, the phone just sits on its charger and you do everything from your PC in a browser: watch live, switch between the front and back camera, choose when it records, and change settings. Recorded clips get copied to a folder on the server (taikhana), where Jellyfin can show them.

You need the mouse only once, for the setup on the phone. After that you can unplug it.

## How it fits together

```
 Poco X2 on the charger                         taikhana (Ubuntu server)
 ┌────────────────────────────┐   live view    ┌─────────────────────────────┐
 │ Sehra Cam                  │ ─────────────▶ │ Your PC browser: dashboard  │
 │  - live view (port 8080)   │                │                             │
 │  - motion detection        │   clips (SMB)  │ /srv/cameras  (Samba share) │
 │  - records 5 min clips     │ ─────────────▶ │   └─ Camera 1/2026-12-13/   │
 └────────────────────────────┘                │ Jellyfin library ◀──────────│
                                               └─────────────────────────────┘
```

The phone does the motion detection and the recording itself, so the server does no video work at all. It just receives finished files into a shared folder.

## Part 1: the server (about 5 minutes, over SSH)

SSH into the server (`ssh bhrigu@taikhana`) and paste these blocks one at a time. It will ask for your own password for `sudo`.

**1. Install Samba (file sharing) and make the folder**

```bash
sudo apt update && sudo apt install -y samba
sudo mkdir -p /srv/cameras
sudo chown bhrigu:bhrigu /srv/cameras
sudo chmod 775 /srv/cameras
```

**2. Give your user a file-sharing password**

```bash
sudo smbpasswd -a bhrigu
```

This is the same `bhrigu` user you already use, but file sharing keeps its own password list, so you set it once here. Type a password twice (nothing shows while you type, that's normal). You'll put the same password into the dashboard later.

**3. Share the folder**

```bash
sudo tee -a /etc/samba/smb.conf > /dev/null <<'EOF'

[cameras]
   path = /srv/cameras
   valid users = bhrigu
   read only = no
   force user = bhrigu
   create mask = 0664
   directory mask = 0775
EOF
sudo systemctl restart smbd
sudo ufw status | grep -q active && sudo ufw allow samba
```

**4. Check it worked**

```bash
testparm -s 2>/dev/null | grep -A3 '\[cameras\]'
```

You should see the `[cameras]` block printed back.

From the server the clips will be at `/srv/cameras`.

## Part 2: the phone (one time, with the mouse)

1. **Get the app.** On the phone, open the browser and go to
   `github.com/bhrigu-sehra/sehra-dj/releases`
   Find the newest **Sehra Cam** release and click the `.apk` file to download it.
2. **Install it.** Open the download. MIUI will ask to allow installs from the browser: allow it, go back, and click *Install*.
3. **Open Sehra Cam** and click the four setup buttons from top to bottom:
   1. *Allow camera and microphone*, then click *Allow* (or *While using the app*) on each popup.
   2. *Allow start after restart*: turn on *Display over other apps* for Sehra Cam, then go back.
   3. *Don't let Android stop it*: choose *Allow* / *No restrictions*.
   4. *MIUI Autostart*: find Sehra Cam in the list and switch it on, then go back.
4. Write down the address the app shows in blue, like `http://192.168.29.57:8080`.
5. Click *Done, hide this screen*. Unplug the mouse, put the phone on the charger and point it where you want.

Tip: in your router's settings, give the phone a fixed (reserved) IP address so the dashboard address never changes.

## Part 3: connect them (on the PC)

1. On your PC open the address from step 4, for example `http://192.168.29.84:8080`. The first time, it asks you to create a user name and password for the dashboard. After that it shows a sign-in screen to anyone who opens it, so others on your Wi-Fi can't watch.
2. Open **Settings → Save recordings to the NAS** and fill in:
   - Save to the NAS: ticked
   - NAS address: `192.168.29.105`
   - Shared folder name: `cameras`
   - Folder inside it: leave empty (or `Clips` if you want a subfolder)
   - NAS user name: `bhrigu`
   - NAS password: the one you typed for `smbpasswd` in Part 1
3. Click **Test NAS connection**. It should say *It works*.
4. Pick a recording mode at the top right: **On motion** (default) or **Always**.

Clips arrive as `/srv/cameras/Camera 1/2026-12-13/Camera 1 2026-12-13 18-05-00.mp4`. They're copied once each clip finishes, so the newest footage shows up a few minutes after it happens. Clips wait on the phone if the server is off and go across when it's back.

## Part 4 (optional): watch clips in Jellyfin

First check how Jellyfin runs on the server:

```bash
docker ps --format '{{.Names}}  {{.Image}}' | grep -i jellyfin
```

- **If that prints a line, Jellyfin is in Docker.** Add this under `volumes:` for Jellyfin in its `docker-compose.yml`, then run `docker compose up -d` in that folder:
  ```
  - /srv/cameras:/media/cameras:ro
  ```
  The folder to use in Jellyfin is `/media/cameras`.
- **Jellyfin installed through CasaOS:** open Jellyfin's settings in CasaOS (the three dots on its tile, then *Settings*), and under *Volumes* add host `/srv/cameras` and container `/cameras`, then save. The folder to use in Jellyfin is `/cameras`.
- **If it prints nothing, Jellyfin is installed directly.** The folder to use is `/srv/cameras`. The clips are readable by everyone on the server, so Jellyfin can see them.

Then in Jellyfin: *Dashboard → Libraries → Add Media Library*, type **Home Videos and Photos**, add that folder, save.

## Part 5 (recommended): updates with zero clicks

Sehra Cam checks GitHub for a new version every 6 hours. Android normally wants someone to click *Install* on the phone for that. The way around it is to make Sehra Cam the phone's **device owner**, a one-time step done from the server over Wi-Fi (no cable). After that, updates install by themselves, and the app also grants its own camera and microphone permissions.

Without this step, the dashboard still shows *Update available* under *Settings → Updates*, and the install needs one mouse click on the phone.

**Before you start:** Android only allows this on a phone with no accounts on it.

1. On the phone: *Settings → Accounts & sync*. Remove any Google and Mi accounts for now (you can add them back at the end).
2. Also turn off *Second space* and *Dual apps* if you ever turned them on. MIUI counts them as extra users and Android refuses.

**On the phone, with the mouse:**

3. *Settings → About phone*, then click *MIUI version* 7 times until it says you're a developer.
4. *Settings → Additional settings → Developer options*. Turn on **USB debugging** and **Wireless debugging**. If you see **USB debugging (Security settings)**, turn that on too. MIUI asks you to sign in to a Mi account for it, so sign in, switch it on, then remove the Mi account again.
5. Click *Wireless debugging* (the words, not the switch), then **Pair device with pairing code**. Leave that screen open. It shows an address like `192.168.29.84:37145` and a 6-digit code.

**On the server, over SSH:**

```bash
sudo apt install -y adb
adb pair 192.168.29.84:37145 123456
```

Use the address and code from the phone. Then look at the main *Wireless debugging* screen on the phone for the *IP address & port* (a different port), and run:

```bash
adb connect 192.168.29.84:41023
adb shell dpm set-device-owner com.sehra.cam/.AdminReceiver
```

It should say `Success: Device owner set`. Turn *Wireless debugging* off again on the phone and add your accounts back if you want them. Under *Settings → Updates* the dashboard now shows *Silent updates: On*.

If `dpm` says *there are already some accounts* or *several users*, go back to steps 1 and 2. If it says *Unknown admin*, the phone has an old version of Sehra Cam, so update it first (`adb install -r SehraCam-1.0.x.apk` works while you're connected).

To undo it (only needed if you ever want to uninstall Sehra Cam): *Settings → Updates → Stop being device owner* in the dashboard.

## Keeping the server from filling up

Over SSH, this deletes clips older than 14 days:

```bash
sudo find /srv/cameras -name '*.mp4' -mtime +14 -delete
```

To do it every night at 3 AM, run `sudo crontab -e` and add:

```
0 3 * * * find /srv/cameras -name '*.mp4' -mtime +14 -delete
```

## More cameras

Each phone runs Sehra Cam with its own name (*Camera 1*, *Camera 2*, ...) and login. Clips land in a folder per camera on the server, like `/srv/cameras/Camera 2/2026-12-14/Camera 2 2026-12-14 08-15-00.mp4`, so they stay apart in Jellyfin too.

To see them all at once, open any one camera's dashboard, go to *Settings → Cameras*, and add the others (cameras on the same Wi-Fi show up there to click). They then appear side by side under **All cameras** at the top. That phone fetches the other pictures for you, so you only sign in once.

## Zoom

Under the live view there's a zoom slider, and **+** and **−** buttons on the picture. You can also scroll the mouse wheel over the picture, or pinch with two fingers on a phone. Double-click the picture to go back to the full view. This is the camera's own zoom, so you see real detail, not a blown-up picture. Recordings are zoomed too while it's on, so the camera goes back to the full view by itself 10 minutes after you last zoomed.

## Webcam for Google Meet and OBS

The dashboard has a clean view with nothing drawn on it, at `http://<phone-ip>:8080/webcam`. It runs smoother (25 frames a second by default) while it's open.

- **OBS:** *Sources → + → Browser*. URL `http://192.168.29.84:8080/webcam?key=yourpassword`, width 1280, height 720. Add `&fill=1` to fill the frame edge to edge.
- **Google Meet (or Zoom, Teams):** in OBS click **Start Virtual Camera**, then choose **OBS Virtual Camera** as the camera in the meeting. Your voice still comes from the PC's microphone.

## Power use

The phone only does work someone needs. With nobody watching, it makes no live pictures at all, and just checks for motion 3 times a second (or once a second when recording is set to *Off* or *Always*). Live pictures start the moment you open the dashboard or a stream, and stop a few seconds after you close it.

Opening the live view in more places costs very little: each picture is made once and sent to every viewer. Two things do add work. The webcam view (`/webcam`) needs a second, clean picture and runs at 25 frames a second, so close it when you're not in a meeting or streaming. And charging makes heat too.

If the phone warms up past 42°C, the live view slows to 8 frames a second, and past 45°C to 3, until it cools down. Recording isn't affected. The dashboard shows a *Warm* or *Hot* tag while this is happening.

## WhatsApp control and intruder alerts (n8n + WAHA)

Your NAS already runs n8n and WAHA, so the phone doesn't need anything WhatsApp-related. It only talks to n8n, and n8n talks to WhatsApp. This costs the phone almost nothing: it sends a message only when something happens.

What you get:

| Send on WhatsApp | What happens |
| --- | --- |
| `cam status` | Battery, temperature, on or off, recording, last motion |
| `cam off` / `cam on` | Stops or starts the camera |
| `cam secure on` / `cam secure off` | Intruder alerts with a picture on every motion (at most one a minute by default) |
| `cam snap` | Sends a picture right now |
| `cam zoom 3` / `cam zoom out` | Zooms the camera in 3× (any number up to what the camera allows) and sends a picture, or goes back to the full view |
| `cam` | The list of commands |

Every command starts with `cam`, so normal chats are left alone. With more cameras, add the number: `cam snap 2`, `cam off 1`. Without a number, it goes to every camera.

**1. Get the camera's API key.** In the dashboard, *Settings → WhatsApp and automations*. Copy the API key.

**2. Import the two workflows into n8n.** In n8n: *Workflows → Add workflow → ⋯ → Import from URL*, once for each:

- `https://raw.githubusercontent.com/bhrigu-sehra/sehra-dj/claude/project-thread-tkcxx3/camera/n8n/sehracam-whatsapp-commands.json`
- `https://raw.githubusercontent.com/bhrigu-sehra/sehra-dj/claude/project-thread-tkcxx3/camera/n8n/sehracam-alerts.json`

In each workflow, open the **Handle** node and change the lines at the top:

- `MY_CHAT`: your WhatsApp number with the country code and `@c.us`, like `919812345678@c.us`. Only messages from this number are obeyed.
- `WAHA`: where WAHA runs, like `http://192.168.29.105:3000`, plus `WAHA_KEY` if you set an API key in WAHA.
- `CAMERAS` (commands workflow only): the phone's address and the API key from step 1.

Save both and switch them to **Active**.

**3. Point WAHA at n8n.** In the WAHA dashboard, open your session's settings, add a webhook with the address `http://192.168.29.105:5678/webhook/sehracam-whatsapp`, and tick the `message` event. If WAHA runs on your own WhatsApp number (you'd message yourself), tick `message.any` instead.

**4. Point the camera at n8n.** Back in the dashboard, *Settings → WhatsApp and automations*:

- n8n webhook address: `http://192.168.29.105:5678/webhook/sehracam-alert`
- Click **Send a test alert**. A picture should arrive on WhatsApp.
- Turn on **Secure mode** whenever you want alerts (or just send `secure on`).

Tip: give the phone a fixed IP address in your router, so n8n always finds it.

## Charging loop with the Aziot plug

Android won't let an app stop charging, so the plug does it: the server reads the phone's battery and switches the plug **off at 100%** and **on at 40%** (change both in the dashboard under *WhatsApp and automations*). If the phone gets hot it switches off early, and if the phone stops answering it switches the plug on so the battery never runs flat.

Aziot plugs run on Tuya, the same system as the Smart Life app. The server needs the plug's local key once, which comes from a free Tuya developer account.

**1. Get the plug's key (one time, about 10 minutes).**

1. If the plug is only in the Aziot app, also add it to the **Smart Life** app (same Wi-Fi setup).
2. Sign up at `iot.tuya.com`. Create a *Cloud project*: industry *Smart Home*, data centre *India*.
3. In the project: *Devices → Link App Account → Add App Account*, and scan the QR code with the Smart Life app.
4. Note the project's *Access ID* and *Access Secret* on its *Overview* page.

**2. On the server, over SSH:**

```bash
python3 -m venv ~/.sehracam-venv
~/.sehracam-venv/bin/pip install tinytuya
mkdir -p ~/sehracam && cd ~/sehracam
~/.sehracam-venv/bin/python -m tinytuya wizard
```

Paste the Access ID and Secret, pick region `in`, and say yes to scanning. It prints each device with its `id`, `key`, `ip` and `version`. Find the plug.

**3. Fill in the settings file:**

```bash
mkdir -p ~/.config/sehracam
nano ~/.config/sehracam/charge-loop.json
```

```json
{
  "phone": "http://192.168.29.84:8080",
  "apiKey": "API key from the dashboard",
  "plugId": "id from the wizard",
  "plugIp": "ip from the wizard",
  "plugKey": "key from the wizard",
  "plugVersion": 3.3
}
```

**4. Download the script and try it:**

```bash
curl -fsSL -o ~/sehracam/charge-loop.py https://raw.githubusercontent.com/bhrigu-sehra/sehra-dj/claude/project-thread-tkcxx3/camera/tools/charge-loop.py
~/.sehracam-venv/bin/python ~/sehracam/charge-loop.py
```

It prints the battery level and what it did. To run it every 2 minutes, `crontab -e` and add:

```
*/2 * * * * $HOME/.sehracam-venv/bin/python $HOME/sehracam/charge-loop.py >> $HOME/sehracam/charge-loop.log 2>&1
```

## Watching from outside the house

Install Tailscale on the phone (with the mouse, once) and sign in to your tailnet. The app then also shows a `100.x.x.x` address, and that address works from anywhere your PC or iPhone is on Tailscale.

## Using the camera in other apps

The live video is a standard MJPEG stream, so VLC, Home Assistant, go2rtc or Frigate can use it:

- Live video: `http://<phone-ip>:8080/stream.mjpeg`
- One picture: `http://<phone-ip>:8080/snapshot.jpg`

These need your dashboard login. Either give the app your user name and password, or add `?key=yourpassword` to the end of the link.

## If something's off

| What you see | What to do |
| --- | --- |
| Dashboard won't open | Check the phone is on Wi-Fi and the address is right. The address is also in the phone's notification. |
| "Camera permission not granted" | Plug the mouse in, open Sehra Cam, click button 1. |
| Forgot the dashboard login | Over SSH, create an empty file named `RESET-LOGIN` in that camera's folder on the server, for example `touch "/srv/cameras/Cameras/Camera 1/RESET-LOGIN"`. Within a minute the phone clears its login, and the next visit to the dashboard asks you to make a new one. |
| Picture is sideways | Click **Rotate** under the live view until it looks right, or set *Settings → Camera and picture → Picture orientation*. Auto follows how the phone is placed. |
| "The NAS rejected the user name or password" | Set it again on the server: `sudo smbpasswd -a bhrigu`. |
| "Couldn't reach the NAS" | Check the address, and on the server run `systemctl status smbd` (it should say *active*). |
| Camera stops after a restart | Make sure buttons 2 and 4 in the app show as done. |
| Phone gets hot | Lower *Live view frames per second* to 5 to 8, or the size to Small. |
