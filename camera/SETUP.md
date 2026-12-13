# Sehra Cam setup

Sehra Cam turns the old Poco X2 into a security camera for the home server. Once it's set up, the phone just sits on its charger and you do everything from your PC in a browser: watch live, switch between the front and back camera, choose when it records, and change settings. Recorded clips get copied to a folder on the i3 laptop, where Jellyfin can show them.

You need the mouse only once, for the setup on the phone. After that you can unplug it.

## How it fits together

```
 Poco X2 on the charger                         i3 laptop (Windows)
 ┌────────────────────────────┐   live view    ┌───────────────────────────┐
 │ Sehra Cam                  │ ─────────────▶ │ Browser: the dashboard    │
 │  - live view (port 8080)   │                │                           │
 │  - motion detection        │   clips (SMB)  │ C:\Cameras  (shared)      │
 │  - records 5 min clips     │ ─────────────▶ │   └─ PhoneCam\2026-12-13\ │
 └────────────────────────────┘                │ Jellyfin library ◀────────│
                                               └───────────────────────────┘
```

The phone does the motion detection and the recording itself, so the laptop does no video work at all. It just receives finished files into a normal Windows shared folder.

## Part 1: the laptop (about 5 minutes)

You can do this in Windows, or from the Linux terminal over SSH. Pick one.

### Option A: in Windows (PowerShell)

Open **PowerShell as administrator** (Start menu, type `powershell`, right-click it, *Run as administrator*) and paste these lines one at a time. Pick your own password in the second line.

```powershell
New-Item -ItemType Directory -Force C:\Cameras
net user sehracam "PickAStrongPassword1" /add
net user sehracam /expires:never
wmic useraccount where "name='sehracam'" set PasswordExpires=false
icacls C:\Cameras /grant "sehracam:(OI)(CI)M"
New-SmbShare -Name cameras -Path C:\Cameras -ChangeAccess sehracam
Enable-NetFirewallRule -DisplayGroup "File and Printer Sharing"
```

What that did: made a folder `C:\Cameras`, made a small Windows account called `sehracam` that is only used by the phone, and shared the folder on your home network as `cameras`.

If your home Wi-Fi shows as a *Public* network in Windows, sharing stays blocked. Fix it with:

```powershell
Get-NetConnectionProfile | Set-NetConnectionProfile -NetworkCategory Private
```

### Option B: from the Linux terminal (SSH)

If you'd rather stay in the terminal, Windows can be driven from WSL. Run this from your SSH session (it opens an admin PowerShell window on the laptop, so someone needs to click *Yes* on the laptop once):

```bash
powershell.exe -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoExit','-Command','New-Item -ItemType Directory -Force C:\Cameras; net user sehracam PickAStrongPassword1 /add; icacls C:\Cameras /grant sehracam:(OI)(CI)M; New-SmbShare -Name cameras -Path C:\Cameras -ChangeAccess sehracam; Enable-NetFirewallRule -DisplayGroup ''File and Printer Sharing'''"
```

From Linux you'll see the clips at `/mnt/c/Cameras`.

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
   - NAS user name: `sehracam`
   - NAS password: the one you picked in Part 1
3. Click **Test NAS connection**. It should say *It works*.
4. Pick a recording mode at the top right: **On motion** (default) or **Always**.

Clips arrive as `C:\Cameras\PhoneCam\2026-12-13\PhoneCam_2026-12-13_18-05-00.mp4`. They're copied once each clip finishes, so the newest footage shows up a few minutes after it happens. Clips wait on the phone if the laptop is off and go across when it's back.

## Part 4 (optional): watch clips in Jellyfin

Jellyfin needs to see the `C:\Cameras` folder, then you add it as a library.

- **Jellyfin installed on Windows:** nothing to mount, use `C:\Cameras`.
- **Jellyfin in Docker:** add this to the Jellyfin container's volumes and restart it:
  ```
  - /mnt/c/Cameras:/media/cameras:ro
  ```
  (With Docker Desktop on Windows the left side can also be `C:/Cameras`.)
- **Jellyfin installed inside WSL:** use the path `/mnt/c/Cameras` directly.

Then in Jellyfin: *Dashboard → Libraries → Add Media Library*, type **Home Videos and Photos**, folder `C:\Cameras` (or `/media/cameras` in Docker), save.

## Keeping the laptop from filling up

From the Linux terminal, this deletes clips older than 14 days:

```bash
find /mnt/c/Cameras -name '*.mp4' -mtime +14 -delete
```

To do it every night at 3 AM, run `crontab -e` and add:

```
0 3 * * * find /mnt/c/Cameras -name '*.mp4' -mtime +14 -delete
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
| "The NAS rejected the user name or password" | Re-check the `sehracam` password. On the laptop: `net user sehracam NewPassword`. |
| "Couldn't reach the NAS" | Laptop asleep, wrong address, or the network is set to Public (see Part 1). |
| Camera stops after a restart | Make sure buttons 2 and 4 in the app show as done. |
| Phone gets hot | Lower *Live view frames per second* to 5 to 8, or the size to Small. |
