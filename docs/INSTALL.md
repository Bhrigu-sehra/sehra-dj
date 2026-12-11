# Installing Sehra DJ on your iPhone

This gets Sehra DJ onto your phone with a free Apple ID, no Mac needed. You do the USB part once, from taikhana. After that, updates come straight through SideStore on the phone.

Budget about 30 minutes the first time. Most of it is waiting for things to download.

## What you need

- Your iPhone, with a passcode set, and its USB cable
- taikhana (the Dell laptop), with its own screen and keyboard handy
- Your Apple ID and password. These only ever go into iloader and SideStore, never into this repo or anywhere else
- Tailscale on the phone, signed in to your tailnet (you already have this)

## Part 1: Get the phone ready

1. On the iPhone, install **LocalDevVPN** from the App Store. Open it, tap **Connect** and allow the VPN profile. SideStore uses this little local VPN to sign apps on the phone by itself, so leave the app installed.
2. Keep the phone unlocked and close by for the next part.

## Part 2: Install SideStore from taikhana (one time, over USB)

SideStore has to be put on the phone once from a computer. The tool for that is **iloader**, and it runs on Linux. It has a normal window, so the easiest way is to run it on the laptop's own screen.

1. On taikhana, make sure the USB helper is installed:

   ```bash
   sudo apt update
   sudo apt install -y usbmuxd libimobiledevice-utils libfuse2t64
   ```

2. Download the newest Linux build of iloader from its [releases page](https://github.com/nab138/iloader/releases). The `.AppImage` file is the simplest; a `.deb` works too if that's what you see. Then:

   ```bash
   cd ~/Downloads
   chmod +x iloader*.AppImage
   ```

3. Plug the iPhone into the laptop with the cable. On the phone, tap **Trust** and enter your passcode. You can check the laptop sees it with:

   ```bash
   idevice_id -l
   ```

   It should print one long ID. If it prints nothing, unplug and replug, and unlock the phone.

4. Start iloader.
   - **If the laptop shows a desktop:** double-click the AppImage, or run `./iloader*.AppImage` in a terminal there.
   - **If the laptop only shows a text login (no desktop):** install a tiny window system once and launch iloader straight into it. Log in on the laptop's own keyboard, not over SSH, then:

     ```bash
     sudo apt install -y --no-install-recommends xserver-xorg xinit openbox
     xinit "$HOME/Downloads/$(ls ~/Downloads | grep -i 'iloader.*AppImage' | head -1)" -- :1
     ```

     When you close iloader, you drop back to the text screen. Nothing else on the NAS changes.

5. In iloader: click **Refresh**, sign in with your Apple ID, approve the sign-in on your iPhone and type the code into iloader.
6. Click your iPhone's name, tap **Trust** on the phone if it asks again, and wait for the name to turn blue.
7. Click **SideStore (Stable)** and wait for "SideStore Installed!". iloader also drops the pairing file onto the phone for you.
8. Unplug the phone. That's the only USB step, ever.

## Part 3: Finish setting up SideStore on the phone

1. **Trust the developer profile.** Settings > General > VPN & Device Management. Under Developer App, tap your Apple ID, then **Trust**.
2. **Turn on Developer Mode.** Settings > Privacy & Security > Developer Mode. Switch it on, let the phone restart, then tap **Turn On** and enter your passcode.
3. Open **LocalDevVPN** and tap **Connect**.
4. Open **SideStore**. Allow local network and notifications. In SideStore's Settings, sign in with your Apple ID.

## Part 4: Add the Sehra DJ source and install the app

1. In SideStore, go to **Sources**, tap **+**, and paste:

   ```
   https://github.com/bhrigu-sehra/sehra-dj/releases/latest/download/apps.json
   ```

2. Open the source, tap **Sehra DJ**, then **Get** (or **Free**). SideStore downloads the app and signs it with your Apple ID.
3. Open Sehra DJ. The server box is already filled in with `http://taikhana.tail7e02ce.ts.net:8097`. Type your Jellyfin username and password and you're in.

Tip: if the app can't reach the server, check Tailscale is on. On the home Wi-Fi you can also use `http://192.168.29.105:8097`.

## Keeping it working

- **Every 7 days** a free Apple ID's signature runs out. SideStore refreshes it in the background as long as LocalDevVPN is connected. If you see a countdown getting low, open SideStore, connect LocalDevVPN and tap **Refresh All**.
- **Updates:** whenever a new build is published, SideStore shows an update for Sehra DJ. Tap **Update**. Your sign-in, queue and theme stay put.
- **Limits:** a free Apple ID can have 3 sideloaded apps at once (SideStore counts as one) and 10 app installs per week. Sehra DJ uses one slot.
- **LocalDevVPN and Tailscale both use the VPN slot.** iOS runs one VPN at a time. Switch LocalDevVPN on only when SideStore needs to install or refresh, then switch back to Tailscale for music away from home.

## In the car

There's no Sehra DJ icon in CarPlay (that needs a paid Apple account). Start music on the phone before you drive: **Shuffle all** or **Continue** on the home screen is one tap. Once it's playing, CarPlay's Now Playing screen and the steering wheel buttons control it like any music app.

## If something goes wrong

| Problem | Try this |
| --- | --- |
| iloader doesn't see the phone | Unlock the phone, replug the cable, run `sudo systemctl restart usbmuxd`, then click Refresh |
| "Maximum number of apps" in SideStore | Remove an old sideloaded app in SideStore, then try again |
| App won't open, says it's expired | Connect LocalDevVPN, open SideStore, tap Refresh All |
| Songs won't play away from home | Turn on Tailscale (and off LocalDevVPN) |
| Sign-in fails | Check the same username and password work in Jellyfin's web page |

iloader keeps its logs in `~/.local/share/me.nabdev.iloader/logs/` on taikhana if you need to dig deeper.
