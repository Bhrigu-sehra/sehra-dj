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
 │  - records 5 min clips     │ ─────────────▶ │   └─ PhoneCam/2026-12-13/   │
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

1. On your PC open the address from step 4, for example `http://192.168.29.57:8080`. You'll see the live view.
2. Open **Settings → Save recordings to the NAS** and fill in:
   - Save to the NAS: ticked
   - NAS address: `192.168.29.105`
   - Shared folder name: `cameras`
   - Folder inside it: leave empty (or `Clips` if you want a subfolder)
   - NAS user name: `bhrigu`
   - NAS password: the one you typed for `smbpasswd` in Part 1
3. Click **Test NAS connection**. It should say *It works*.
4. Pick a recording mode at the top right: **On motion** (default) or **Always**.

Clips arrive as `/srv/cameras/PhoneCam/2026-12-13/PhoneCam_2026-12-13_18-05-00.mp4`. They're copied once each clip finishes, so the newest footage shows up a few minutes after it happens. Clips wait on the phone if the server is off and go across when it's back.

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

## Keeping the server from filling up

Over SSH, this deletes clips older than 14 days:

```bash
sudo find /srv/cameras -name '*.mp4' -mtime +14 -delete
```

To do it every night at 3 AM, run `sudo crontab -e` and add:

```
0 3 * * * find /srv/cameras -name '*.mp4' -mtime +14 -delete
```

## Watching from outside the house

Install Tailscale on the phone (with the mouse, once) and sign in to your tailnet. The app then also shows a `100.x.x.x` address, and that address works from anywhere your PC or iPhone is on Tailscale. Setting a dashboard password under *Settings → Security* is a good idea then.

## Using the camera in other apps

The live video is a standard MJPEG stream, so VLC, Home Assistant, go2rtc or Frigate can use it:

- Live video: `http://<phone-ip>:8080/stream.mjpeg`
- One picture: `http://<phone-ip>:8080/snapshot.jpg`

## If something's off

| What you see | What to do |
| --- | --- |
| Dashboard won't open | Check the phone is on Wi-Fi and the address is right. The address is also in the phone's notification. |
| "Camera permission not granted" | Plug the mouse in, open Sehra Cam, click button 1. |
| Picture is sideways | *Settings → Camera and picture → Rotate picture*, try 90 or 270. |
| "The NAS rejected the user name or password" | Set it again on the server: `sudo smbpasswd -a bhrigu`. |
| "Couldn't reach the NAS" | Check the address, and on the server run `systemctl status smbd` (it should say *active*). |
| Camera stops after a restart | Make sure buttons 2 and 4 in the app show as done. |
| Phone gets hot | Lower *Live view frames per second* to 5 to 8, or the size to Small. |
