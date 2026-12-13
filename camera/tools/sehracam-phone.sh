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
    *) echo "No phone found over USB. Check the cable and that USB debugging is on."; exit 1 ;;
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

case "${1:-}" in
  setup)
    need_phone
    if [ -z "$(installed_version)" ]; then "$0" update --force; exit 0; fi
    grant_all
    start_app
    ;;
  update)
    need_phone
    echo "Checking GitHub for the newest Sehra Cam…"
    url=$(curl -fsSL "https://api.github.com/repos/$REPO/releases?per_page=40" \
      | grep -o '"browser_download_url": *"[^"]*/SehraCam-[0-9.]*\.apk"' | sed -E 's/.*"(https[^"]*)"/\1/' | sort -V | tail -1)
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
    sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
