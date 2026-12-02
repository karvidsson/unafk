#!/usr/bin/env bash
# Build the Linux (Hyprland) host, install it to ~/.local/bin and start it as
# a systemd user service that runs whenever you are logged in to Hyprland.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$HOME/.local/bin/unafk-host"
UNIT="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/unafk-host.service"

for t in gpu-screen-recorder parec tailscale; do
    command -v "$t" >/dev/null || echo "warning: $t not found; install it for full function" >&2
done
[ -w /dev/uinput ] || echo "warning: /dev/uinput is not writable; pointer and keys will not work" >&2

mkdir -p "$(dirname "$BIN")" "$(dirname "$UNIT")"
(cd host && go build -o "$BIN.tmp" .)
mv "$BIN.tmp" "$BIN"

cat > "$UNIT" <<UNIT
[Unit]
Description=unafk host (share this screen with the unafk apps)
After=graphical-session.target tailscaled.service
PartOf=graphical-session.target

[Service]
ExecStart=$BIN
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
UNIT

systemctl --user daemon-reload
systemctl --user enable unafk-host.service
systemctl --user restart unafk-host.service
echo "installed $BIN; logs: journalctl --user -u unafk-host -f"
