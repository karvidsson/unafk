#!/bin/sh
# Install the unafk host on a Linux computer running Hyprland:
#
#   curl -fsSL https://unafk.app/install | sh
#
# It downloads the latest released host for this processor, checks it against
# the release's checksums, puts it in ~/.local/bin and starts it as a systemd
# user service that runs whenever you are logged in to Hyprland. Nothing needs
# root. Run it again to repair an install; the host updates itself after that.
#
# To remove it:
#   systemctl --user disable --now unafk-host
#   rm ~/.local/bin/unafk-host ~/.config/systemd/user/unafk-host.service
set -eu

RELEASE="https://github.com/karvidsson/unafk/releases/latest/download"
BIN="$HOME/.local/bin/unafk-host"
UNIT="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/unafk-host.service"

say() { printf '%s\n' "$*"; }
fail() { say "unafk: $*" >&2; exit 1; }

[ "$(uname -s)" = Linux ] || fail "this installs the Linux host. For a Mac, download it at https://unafk.app"
case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) fail "no build for $(uname -m) processors" ;;
esac
command -v curl >/dev/null || fail "curl is needed"
command -v sha256sum >/dev/null || fail "sha256sum is needed"
command -v systemctl >/dev/null || fail "systemd is needed to run the host as a service"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
file="unafk-host-linux-$arch.tar.gz"
say "Downloading the unafk host ($arch)"
curl -fsSL -o "$tmp/$file" "$RELEASE/$file"
curl -fsSL -o "$tmp/SHA256SUMS" "$RELEASE/SHA256SUMS"
(cd "$tmp" && grep " $file\$" SHA256SUMS | sha256sum -c - >/dev/null) || fail "the download does not match the release's checksum"
tar -xzf "$tmp/$file" -C "$tmp" unafk-host

mkdir -p "$(dirname "$BIN")" "$(dirname "$UNIT")"
install -m 755 "$tmp/unafk-host" "$BIN.new"
mv "$BIN.new" "$BIN"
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
systemctl --user enable unafk-host.service >/dev/null 2>&1
systemctl --user restart unafk-host.service

say "Installed unafk host $("$BIN" --version) and started it."
say "Logs: journalctl --user -u unafk-host -f"

# What the host needs around it. None of this stops the install.
[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || pgrep -x Hyprland >/dev/null 2>&1 || say "Note: the host works with Hyprland, which does not seem to be running."
missing=""
for tool in tailscale gpu-screen-recorder parec wtype; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
[ -z "$missing" ] || say "Not found:$missing. Install them for the picture (gpu-screen-recorder), sound (parec), text (wtype) and the network (tailscale)."
[ -w /dev/uinput ] || say "No write access to /dev/uinput: mouse and keys will not work. Add yourself to the input group, or add a udev uaccess rule."
say "Then open unafk on your phone or headset: this computer is in the list."
