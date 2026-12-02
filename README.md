# unafk

Remote desktop for Meta Quest headsets. Your computer's screen appears as a
window in the headset, and the headset's pointer and keyboard control it.

Tailscale is built into the headset app, so it reaches your computers from any
network without a separate VPN app. Signing in to your tailnet is the only
setup, and it is also the whole access model: the host accepts connections
only from devices owned by the same Tailscale user.

**Status: working proof of concept.** The host runs on macOS only. Expect
rough edges; see [Known gaps](#known-gaps).

Not affiliated with Meta or Tailscale.

## What it does

- Lists the devices on your tailnet; pick one to open its desktop.
- Streams the screen as hardware-encoded H.264, up to 1440p at 60 frames per
  second on a direct connection.
- Sends pointer, scroll and keyboard input (controllers, hands, the on-screen
  keyboard, or a Bluetooth keyboard and mouse).
- Plays the computer's sound in the headset.
- Adds virtual screens to the Mac that exist only in the headset, opens each
  screen in its own window, and switches which screen is the main one.

## Layout

One repository, two apps and the host they connect to:

| Path | What it is |
| --- | --- |
| `app/` | The headset app (unafk). Kotlin: 2D windows that Horizon OS places, and an immersive workspace built on Meta Spatial SDK. |
| `android/` | The Android app (unafk): the same remote desktop for an Android phone or tablet with a monitor, keyboard and mouse plugged in. Early and untested. |
| `shared/` | Code both apps use: Tailscale sign-in, the device list, and the connection to a host. |
| `tsbridge/` | Go library that runs a Tailscale node inside the app (`tsnet`). Built into `app/libs/tsbridge.aar` with gomobile. |
| `host/` | The program on the computer being controlled (macOS). Go, with Objective-C for capture and displays. |
| `host/capture/` | `unafk-capture`, the helper the host starts per session: ScreenCaptureKit capture, VideoToolbox encoding, system audio. |
| `scripts/` | Build scripts. |

## Requirements

- A Mac on macOS 13 or later to be controlled, with the Tailscale app signed
  in, and `ffmpeg` from Homebrew (used only for the test pattern shown when
  Screen Recording is not allowed).
- A Quest headset in developer mode.
- To build: Go, `gomobile` and `gobind`, JDK 21, the Android SDK with an NDK,
  and the Xcode command line tools.

## Build and install

```bash
. ./env.sh                          # tool locations; edit or override as needed

# Headset app
./scripts/build-bridge.sh           # needed once, and after changing tsbridge/
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk

# Mac host
./scripts/make-signing-identity.sh  # once per machine, see below
./scripts/build-host.sh             # builds build/unafk-host.app
cp -R build/unafk-host.app /Applications/
open /Applications/unafk-host.app
```

On first run, allow **unafk-host** in System Settings → Privacy &
Security under both **Screen Recording** and **Accessibility**, then restart
the host. It has no window; it logs to `~/Library/Logs/unafk-host.log`.
Quit it with `pkill -f unafk-host`.

### Why the signing identity

macOS remembers those two approvals per code signature. Without a fixed
signature every rebuild has to be approved again. `make-signing-identity.sh`
creates a self-signed certificate in its own keychain file under `signing/`
(git-ignored) and adds that keychain to your search list. Skip it and the host
is ad-hoc signed instead.

Android app: `./gradlew :android:assembleDebug`, then
`adb install -r android/build/outputs/apk/debug/android-debug.apk`.

## Using it

1. Open **unafk** in the headset (under Unknown Sources).
2. The first time, scan the QR code with your phone and approve the headset in
   Tailscale.
3. Pick a computer from the list.

In the stream window, **Screens** lists the computer's displays, adds or
removes virtual ones, opens a display in another window and sets the main
display. **Keyboard** opens the on-screen keyboard.

While the host runs it keeps the Mac's display awake, because a sleeping
display captures as black and then locks.

## Protocol

Everything goes over TCP port 47800 on the host's Tailscale address. The first
line a client sends says what the connection is for.

**Video and input** — `{"h":1440,"fps":60,"kbps":20000,"display":0}`

1. host → client: one JSON line,
   `{"display":3,"w":2560,"h":1440,"fps":60,"screen":true,"control":true}`
2. host → client: raw H.264 (Annex B) until the connection closes
3. client → host, throughout: JSON lines — `m` move, `b` button, `s` scroll,
   `k` key (Android key code), `u` text. Positions are 0–1 within the display.

**Audio** — `{"audio":true}`: the host answers with 48 kHz stereo signed
16-bit PCM, no framing.

**Displays** — `{"cmd":"displays"}`, `{"cmd":"add","w":2560,"h":1440}`,
`{"cmd":"remove","id":11}`, `{"cmd":"main","id":11}`: the host answers with
one JSON line listing the displays and closes.

## Security

- The host listens only on the machine's Tailscale address and on loopback.
- It serves a connection only if `tailscale whois` says the peer belongs to
  the same Tailscale user as the host. Shared-in devices and other users on
  the tailnet are refused.
- Traffic is encrypted by Tailscale (WireGuard). The protocol itself adds no
  encryption or authentication of its own.
- Anyone who can use one of your signed-in devices can control the Mac,
  including while it is unlocked and unattended.

## Debugging

- Headset logs: `adb logcat -s GoLog unafk` (a stats line every 5 s
  while streaming).
- Start a stream without wearing the headset:
  `adb shell am start -n dev.unafk.quest/dev.unafk.MainActivity --es stream <tailscale-ip>`
  Optional: `--ei height 1080`, `--ei kbps 8000`, `--ez snapshot true` (saves a
  decoded frame to the app's `files/snapshot.png`).
- Keep an unworn headset awake:
  `adb shell am broadcast -a com.oculus.vrpowermanager.prox_close`
  (undo with `…automation_disable`).

## Known gaps

- macOS host only.
- Virtual screens use `CGVirtualDisplay`, a macOS class Apple does not
  document. It may stop working in a future macOS release. Virtual screens
  disappear when the host quits.
- Video travels over TCP at a fixed bitrate. On a relayed Tailscale connection
  the app asks for 720p at 3 Mbit/s and plays no sound, but nothing adapts
  during a session.
- Sound is uncompressed and keeps playing on the Mac's own speakers too.
- The host does not start at login.
- If the headset sleeps during the Tailscale sign-in, the app stays on the QR
  code; restart the app after approving.
- On Pixel phones running Android 15 or later, a debug build shows a "not
  16 KB compatible" dialog at launch. It does not apply to Quest.

## Licence

MIT, see [LICENSE](LICENSE). The app embeds [Tailscale](https://github.com/tailscale/tailscale)
(BSD 3-Clause) and uses [ZXing](https://github.com/zxing/zxing) (Apache 2.0).
