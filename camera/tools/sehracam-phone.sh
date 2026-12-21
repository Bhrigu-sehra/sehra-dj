#!/usr/bin/env bash
# Look after the Sehra Cam phone from the server, over the USB charging cable (adb).
# No touching the phone after USB debugging is allowed once.
#
#   sehracam-phone.sh setup        grant every permission and start the camera
#   sehracam-phone.sh update       install the newest Sehra Cam from GitHub if there is one
#   sehracam-phone.sh update --force   reinstall even if it's already the newest
#   sehracam-phone.sh restart      restart the camera app
#   sehracam-phone.sh screenshot   save what the phone screen shows to ~/sehracam-screen.png
#   sehracam-phone.sh status       show the connection, app version and battery
#   sehracam-phone.sh pair IP:PORT CODE   pair over Wi-Fi (Wireless debugging > Pair with code)
#   sehracam-phone.sh connect IP:PORT     connect over Wi-Fi (the port on the Wireless debugging screen)
#   sehracam-phone.sh debloat      remove MIUI and preinstalled apps the camera doesn't need
#   sehracam-phone.sh restore      bring every removed app back
#   sehracam-phone.sh owner        make Sehra Cam the device owner (silent updates from then on)
set -euo pipefail

REPO="bhrigu-sehra/sehra-dj"
PKG="com.sehra.cam"

need_phone() {
  command -v adb >/dev/null || { echo "adb is missing. Install it with: sudo apt install -y adb"; exit 1; }
  adb start-server >/dev/null 2>&1 || true
  local state
  state=$(adb get-state 2>&1 || true)
  case "$state" in
    device) ;;
    *unauthorized*) echo "The phone hasn't allowed this computer yet. Plug the mouse in once and click 'Always allow' then 'OK' on the phone."; exit 1 ;;
    *) echo "No phone found. Over Wi-Fi: run 'pair' then 'connect' first. Over USB: check the cable and USB debugging."; exit 1 ;;
  esac
}

installed_version() {
  adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 versionName | sed 's/.*versionName=//' | tr -d '\r' || true
}

grant_all() {
  echo "Granting permissions…"
  for p in CAMERA RECORD_AUDIO POST_NOTIFICATIONS; do
    adb shell pm grant "$PKG" "android.permission.$p" 2>/dev/null || true
  done
  adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow 2>/dev/null || true   # lets it open itself after a restart
  adb shell appops set "$PKG" RUN_IN_BACKGROUND allow 2>/dev/null || true
  adb shell appops set "$PKG" 10008 allow 2>/dev/null || true                 # MIUI Autostart
  adb shell dumpsys deviceidle whitelist +"$PKG" >/dev/null 2>&1 || true      # no battery restrictions
}

start_app() {
  adb shell am start -n "$PKG/.MainActivity" --ez auto true >/dev/null
  echo "Sehra Cam started."
}

# Apps a headless camera phone doesn't need. Removed for this user only ("pm uninstall --user 0"),
# so nothing is deleted from the system and 'restore' brings every one back. Kept on purpose:
# Chrome, the Camera app, Settings, Files, the keyboard, Google Play services and the MIUI security app.
BLOAT=(
  com.miui.analytics com.miui.msa.global com.miui.daemon com.miui.bugreport com.miui.hybrid com.miui.hybrid.accessory
  com.miui.yellowpage com.miui.miservice com.miui.cloudservice com.miui.cloudbackup com.miui.micloudsync
  com.xiaomi.mipicks com.xiaomi.discover com.xiaomi.glgm com.xiaomi.midrop com.xiaomi.payment com.mipay.wallet.in
  com.mi.globalbrowser com.mi.globalminusscreen com.miui.android.fashiongallery com.miui.videoplayer com.miui.player
  com.miui.weather2 com.miui.notes com.miui.compass com.miui.fm com.miui.calculator com.android.email
  com.miui.screenrecorder com.miui.huanji com.xiaomi.mirecycle com.miui.contentcatcher com.miui.translation.kingsoft
  com.facebook.appmanager com.facebook.services com.facebook.system com.facebook.katana com.netflix.partner.activation
  com.amazon.mShop.android.shopping com.amazon.appmanager com.linkedin.android com.zhiliaoapp.musically
  com.google.android.youtube com.google.android.apps.youtube.music com.google.android.videos com.google.android.music
  com.google.android.apps.photos com.google.android.gm com.google.android.apps.tachyon com.google.android.apps.docs
  com.google.android.apps.maps com.google.android.feedback com.google.android.apps.subscriptions.red
  com.google.android.apps.googleassistant com.google.android.apps.wellbeing com.google.android.googlequicksearchbox
  com.google.android.apps.magazines com.google.android.apps.podcasts com.google.android.apps.nbu.paisa.user
)

case "${1:-}" in
  pair)
    command -v adb >/dev/null || { echo "adb is missing. Install it with: sudo apt install -y adb"; exit 1; }
    [ $# -eq 3 ] || { echo "Use: $0 pair IP:PORT CODE (from Wireless debugging > Pair device with pairing code)"; exit 1; }
    adb pair "$2" "$3"
    ;;
  connect)
    command -v adb >/dev/null || { echo "adb is missing. Install it with: sudo apt install -y adb"; exit 1; }
    [ $# -eq 2 ] || { echo "Use: $0 connect IP:PORT (the IP address & Port shown on the Wireless debugging screen)"; exit 1; }
    adb connect "$2"
    ;;
  debloat)
    need_phone
    removed=0
    for p in "${BLOAT[@]}"; do
      if adb shell pm list packages "$p" 2>/dev/null | tr -d '\r' | grep -qx "package:$p"; then
        if adb shell pm uninstall --user 0 "$p" 2>/dev/null | grep -q Success; then echo "  removed $p"; removed=$((removed+1)); fi
      fi
    done
    echo "Removed $removed apps. Bring them all back any time with: $0 restore"
    ;;
  restore)
    need_phone
    for p in "${BLOAT[@]}"; do
      adb shell cmd package install-existing "$p" 2>/dev/null | grep -q "installed" && echo "  restored $p" || true
    done
    echo "Done."
    ;;
  owner)
    need_phone
    if adb shell dumpsys account 2>/dev/null | grep -q "Account {"; then
      echo "The phone still has accounts on it (Google or Mi). Remove them in Settings > Accounts first, run this again,"
      echo "and add them back afterwards if you want."
      exit 1
    fi
    adb shell dpm set-device-owner "$PKG/.AdminReceiver"
    echo "Sehra Cam is now the device owner: updates install by themselves from now on."
    ;;
  setup)
    need_phone
    if [ -z "$(installed_version)" ]; then "$0" update --force; exit 0; fi
    grant_all
    start_app
    ;;
  update)
    need_phone
    echo "Checking GitHub for the newest Sehra Cam…"
    n=$(curl -fsSL "https://api.github.com/repos/$REPO/git/matching-refs/tags/camera-v" \
      | grep -o '"ref": *"refs/tags/camera-v1\.0\.[0-9]*"' | grep -o '[0-9]*"$' | tr -d '"' | sort -n | tail -1)
    url=${n:+https://github.com/$REPO/releases/download/camera-v1.0.$n/SehraCam-1.0.$n.apk}
    [ -n "$url" ] || { echo "Couldn't find a Sehra Cam release on GitHub."; exit 1; }
    latest=$(echo "$url" | sed -E 's/.*SehraCam-([0-9.]+)\.apk/\1/')
    current=$(installed_version)
    if [ "$current" = "$latest" ] && [ "${2:-}" != "--force" ]; then
      echo "Already up to date (version $current)."
      exit 0
    fi
    echo "Installing $latest (phone has ${current:-nothing})…"
    tmp=$(mktemp --suffix=.apk)
    trap 'rm -f "$tmp"' EXIT
    curl -fsSL -o "$tmp" "$url"
    if ! out=$(adb install -r -g "$tmp" 2>&1); then
      echo "$out"
      if echo "$out" | grep -q USER_RESTRICTED; then
        echo "MIUI blocked the install. On the phone: Settings > Additional settings > Developer options > turn on 'Install via USB'."
      fi
      exit 1
    fi
    grant_all
    start_app
    echo "Done. Sehra Cam is now version $latest."
    ;;
  restart)
    need_phone
    adb shell am force-stop "$PKG"
    sleep 1
    start_app
    ;;
  screenshot)
    need_phone
    adb exec-out screencap -p > "$HOME/sehracam-screen.png"
    echo "Saved $HOME/sehracam-screen.png"
    ;;
  status)
    need_phone
    echo "Phone:     $(adb shell getprop ro.product.model | tr -d '\r') (Android $(adb shell getprop ro.build.version.release | tr -d '\r'))"
    echo "Sehra Cam: $(installed_version || echo 'not installed')"
    echo "Battery:   $(adb shell dumpsys battery | grep -m1 level | tr -d ' \r')"
    echo "Wi-Fi IP:  $(adb shell ip -4 addr show wlan0 2>/dev/null | grep -o 'inet [0-9.]*' | cut -d' ' -f2)"
    ;;
  *)
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
