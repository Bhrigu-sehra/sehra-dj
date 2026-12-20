# Installing Sehra DJ on Windows, Mac and Android

Every time something changes in the desktop app, GitHub builds a fresh Windows installer and Mac app. You'll find them on the [releases page](https://github.com/bhrigu-sehra/sehra-dj/releases) under the newest **Sehra DJ for Windows and Mac** release (the tags start with `desktop-v`). The iPhone releases sit on the same page, so just look for the desktop ones.

You only need your Jellyfin server address, username and password. Nothing here needs a paid Apple or Microsoft account.

## Windows

1. Download `SehraDJ-...-Windows-Setup.exe` from the newest desktop release.
2. Double-click it. Windows will probably show a blue box saying **Windows protected your PC**. That's because the app isn't signed with a paid certificate, not because anything is wrong with it. Click **More info**, then **Run anyway**.
3. The installer puts Sehra DJ in your Start menu. No admin password needed, it installs just for your user.
4. Open it, type your server address (for example `192.168.1.20:8096`, or your Tailscale name with `:8096`), then your Jellyfin username and password.

To update, download the newer Setup file and run it again. Your sign-in, theme and queue are kept.

If you prefer, there's also an `.msi` file in each release. It does the same thing.

## Mac

A heads-up first: this is your company laptop. Some companies block apps that aren't from the App Store or a known developer, and some don't allow personal apps at all. If you're not sure, check with IT before installing.

1. Download `SehraDJ-...-Mac.dmg` from the newest desktop release. It works on both Apple Silicon and Intel Macs.
2. Open the `.dmg` and drag **Sehra DJ** into **Applications**.
3. Open Sehra DJ from Applications. macOS will say it can't check the app for malicious software and only offer **Done** or **Move to Trash**. Click **Done**.
4. Open **System Settings**, go to **Privacy & Security**, and scroll down to the **Security** section. You'll see a line about Sehra DJ being blocked. Click **Open Anyway**, then confirm with your password or Touch ID.
5. Sehra DJ opens. From now on it opens normally, like any other app.

The old trick of right-clicking the app and choosing **Open** no longer works on recent versions of macOS (Sequoia and later), so step 4 is the way to do it now.

If you're comfortable with Terminal, this one line does the same as steps 3 and 4:

```bash
xattr -dr com.apple.quarantine "/Applications/Sehra DJ.app"
```

To update, download the newer `.dmg` and drag the app into Applications again, replacing the old one. You may need to do the **Open Anyway** step once more after an update.

## Android

1. On the phone, open the [releases page](https://github.com/bhrigu-sehra/sehra-dj/releases) and find the newest **Sehra DJ for Android** release (tags start with `android-v`). Tap `SehraDJ-...-Android.apk` to download it.
2. Open the downloaded file. Android will say your browser isn't allowed to install apps. Tap **Settings**, turn on **Allow from this source**, then go back and tap **Install**.
3. If Play Protect warns about an unknown app, tap **More details**, then **Install anyway**. It's only warning because the app isn't from the Play Store.
4. Open Sehra DJ and allow notifications when it asks. That's what shows the music controls on the lock screen.
5. Sign in with the server address and the Jellyfin username and password you were given. Away from home, Tailscale needs to be on.

To update, download the newer `.apk` and install it over the old one. Your sign-in and queue are kept.

Music keeps playing with the screen off. If it stops after a while on some phones (Samsung, Xiaomi, OnePlus are the usual ones), go to **Settings**, **Apps**, **Sehra DJ**, **Battery** and choose **Unrestricted**.

## Using it

- **Space** plays or pauses. **Ctrl** (or **⌘** on Mac) with the arrow keys skips songs and changes the volume. **Ctrl+K** or **⌘K** jumps to search.
- The media keys on your keyboard, and the Windows or Mac media controls, work too.
- Double-click a song or click its title to play it. The **+** next to a song adds it to your favourites, and **⋯** (or right-click) gives you Play next, Add to queue, Add to playlist, Go to album, Go to artist and Start radio.
- The queue sits on the right. Drag songs to reorder them. Songs you add yourself stay at the top under **Next in queue**, just like on the iPhone.
- Click the artwork in the bottom bar to open **Now Playing**. Drag the ring around the artwork (or scroll on it) to change the volume, and drag across the waveform to jump around in the song.
- Themes are in **Settings**: Dark and Blue, White and Lavender, and the three gradients (Aurora, Dusk, Midnight).
