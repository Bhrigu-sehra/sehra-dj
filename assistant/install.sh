#!/usr/bin/env bash
# Installs (or updates) Sehra on the home server. Run it from the assistant folder:
#   cd ~/sehra-dj/assistant && ./install.sh
# Safe to run again after a `git pull`.
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

echo "== 1/6 System packages"
sudo apt-get update -qq
sudo apt-get install -y -qq python3-venv python3-pip curl git >/dev/null

echo "== 2/6 Python packages (a few minutes the first time)"
[ -d .venv ] || python3 -m venv .venv
.venv/bin/pip install -q --upgrade pip
.venv/bin/pip install -q -r requirements.txt
.venv/bin/pip install -q --no-deps "openwakeword>=0.6,<0.7"

echo "== 3/6 Claude Code"
export PATH="$HOME/.local/bin:$PATH"
if ! command -v claude >/dev/null; then
  curl -fsSL https://claude.ai/install.sh | bash
else
  claude update || true   # Sehra needs v2.1.221 or later so its tools load before Claude answers
fi
claude --version || true

echo "== 4/6 Settings"
mkdir -p ~/.config/sehra ~/.local/share/sehra/tuya
if [ ! -f ~/.config/sehra/config.toml ]; then
  token=$(.venv/bin/python -c "import secrets; print(secrets.token_urlsafe(18))")
  sed "s/CHANGE-ME/$token/" config.example.toml > ~/.config/sehra/config.toml
  echo "Created ~/.config/sehra/config.toml"
fi
token=$(grep -m1 '^token' ~/.config/sehra/config.toml | sed -E 's/.*"(.*)".*/\1/')

echo "== 5/6 Downloading the speech models"
.venv/bin/python - <<'PY'
from sehra_brain import config
from sehra_brain.stt import Transcriber
from sehra_brain.tts import Speaker
cfg = config.load()
Transcriber(cfg["stt"]["model"], cfg["stt"]["language"], 2)
if cfg["wake"]["engine"] == "whisper":
    Transcriber(cfg["wake"]["whisper_model"], cfg["stt"]["language"], 2)
Speaker(cfg["tts"]["voice"], cfg.path_of("tts", "voices_dir"))
print("Models ready.")
PY

echo "== 6/6 Background service"
mkdir -p ~/.config/systemd/user
sed "s#%h/sehra-dj/assistant#$HERE#g" sehra-brain.service > ~/.config/systemd/user/sehra-brain.service
sudo loginctl enable-linger "$USER"   # keep it running when you're not logged in
systemctl --user daemon-reload
systemctl --user enable sehra-brain >/dev/null 2>&1
systemctl --user restart sehra-brain

if command -v ufw >/dev/null && sudo ufw status | grep -q "Status: active"; then
  sudo ufw allow 8765/tcp >/dev/null
fi

cat <<MSG

Sehra is installed and running.

  Your token:   $token
  Logs:         journalctl --user -u sehra-brain -f
  Settings:     ~/.config/sehra/config.toml  (then: systemctl --user restart sehra-brain)

Next, if you haven't yet:
  1. Log Claude Code in to your Claude plan:  claude   (then type /login, and /exit when done)
  2. Open the test page from your laptop (see "Try it" in the README).
MSG
