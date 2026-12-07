# unafk

Instructions for coding agents (and people) working in this repository.
`CLAUDE.md` imports this file; keep the shared instructions here.

Remote desktop for your own computers over Tailscale: a Meta Quest headset
app, an Android phone app, and the host program they connect to, on macOS or
on Linux with Hyprland. Working proof of concept. For contributors, see
`CONTRIBUTING.md`.

## Layout

| Path | What it is |
| --- | --- |
| `host/` | The program on the computer being controlled. Go. On macOS with Objective-C for displays, input and the interface (`ui_darwin.m`: menu bar icon and panel, setup window, session frame). On Linux with Hyprland: `*_linux.go`, no interface. `platform_*.go` hold the paths, capture commands and keep-awake that differ. `state.go` holds who is connected and the settings. |
| `host/capture/` | `unafk-capture`, the helper the host starts per session: ScreenCaptureKit capture, VideoToolbox H.264, system audio. |
| `app/` | The headset app (Meta Quest). Kotlin. 2D windows (`StreamActivity`) and an immersive workspace on Meta Spatial SDK (`WorkspaceActivity`). |
| `android/` | The phone app. Kotlin, plain Android views. For a phone with a monitor, keyboard and mouse attached. |
| `shared/` | Android library both apps use: Tailscale sign-in and device list (`DevicesActivity`), the stream (`ScreenStream`), sound (`HostAudio`), self-update (`Updater`). |
| `tsbridge/` | Go library that runs a Tailscale node inside the apps (`tsnet`), built with gomobile into `app/libs/tsbridge.aar`. |
| `scripts/` | `build-host.sh` (Mac host, universal), `package-host-mac.sh` (installer .dmg and update .zip, notarised when a Developer ID and notary login are there), `build-host-linux.sh` (release tarballs, cross-built), `install-linux.sh` (what `unafk.app/install` serves), `install-host-linux.sh` (build and run from source), `build-bridge.sh`, `publish-app.sh`, `make-signing-identity.sh`, `release.sh` (everything a release offers, into `build/release/`). |
| `host/installer/` | The Mac app icon and the installer window: `render.py` draws them, the results are committed. |
| `host/updatelist/` | Writes and signs `host-update.json`, the list running hosts update from. |

## Building

```
. ./env.sh                                   # JDK, Android SDK, PATH (adb, javap); defaults suit Homebrew on Apple silicon
scripts/build-bridge.sh                      # once, and after changing tsbridge/
./gradlew :app:assembleDebug :android:assembleDebug
scripts/build-host.sh                        # macOS only → build/unafk-host.app
scripts/install-host-linux.sh                # Linux only → ~/.local/bin/unafk-host + user service
scripts/publish-app.sh                       # offers both APKs through the host on this computer
```

- APKs: `app/build/outputs/apk/debug/app-debug.apk`, `android/build/outputs/apk/debug/android-debug.apk`.
- The macOS host builds only on a Mac: it needs cgo, so `GOOS=darwin` cannot be cross-built. It is installed by replacing `/Applications/unafk-host.app` and reopening it. Its log is `~/Library/Logs/unafk-host.log`.
- The host's version is `const version` in `host/state.go`; the build scripts read it from there. A release is one version for the host and both apps.
- Host self-update is `host/update.go` (shared: signed list, download, checks) with `update_darwin.go` (swap the app bundle, only for a build that satisfies the running copy's designated requirement) and `update_linux.go` (replace the binary and exec it). `UNAFK_UPDATE_URL` points a host at another feed for testing; the list must still be signed by the release key. Never change `updateKey` or the Mac signing identity casually: hosts in the field stop updating themselves.
- Published APKs live in `~/Library/Application Support/unafk/` on a Mac and `~/.local/share/unafk/` on Linux (`unafk-quest.apk`, `unafk-android.apk`). Each app's **Update app** button fetches from any reachable host.
- A library module cannot embed a local AAR: `:shared` uses `compileOnly` for `tsbridge.aar`, each app uses `implementation`.
- Bump `versionCode`/`versionName` in the app's `build.gradle.kts` with each build that goes to a device; the version is shown on the device list.
- Linux host: `scripts/install-host-linux.sh` builds `~/.local/bin/unafk-host` and runs it as the systemd user service `unafk-host` (logs: `journalctl --user -u unafk-host`). It needs `gpu-screen-recorder` (video; KMS, so physical monitors only), `wf-recorder` (virtual screens, optional), `parec` (sound), `wtype` (text) and write access to `/dev/uinput`. Settings are in `~/.config/unafk/host.json`.
- App logs: `adb logcat -s GoLog unafk`.

## Checking a change

There are no automated tests. Before calling a change done:

- Host: `go vet ./...` and `go build` in `host/` on the platform you changed.
- Apps: `./gradlew :app:assembleDebug :android:assembleDebug`.
- Anything that changes behaviour: try it by hand, and say what you tried and on which device and host. If it was only compiled, say so.

## Host protocol (TCP 47800, tailnet only)

The first JSON line of a connection decides what it is.

- **Video:** `{"h","fps","kbps","display","cursor"}` → one header line `{"w","h","fps","display","screen","control","nopointer"}`, then H.264 Annex B. `cursor:false` leaves the pointer out of the picture; the header says `nopointer:true` when it did.
- **Input**, as lines on the same connection: `{"t":"m","x","y"}` move, `b` button, `s` scroll, `k` key, `u` text. `x`,`y` are 0–1 across the streamed display; outside that range is allowed during a drag.
- **Sound:** `{"audio":true}` → 48 kHz stereo 16-bit PCM.
- **Screens:** `{"cmd":"displays"|"add"|"remove"|"main", ...}` → `{"displays":[{id,name,w,h,main,virtual,x,y,pw,ph}]}`. `add` creates a virtual screen of `w`×`h`. With `"take":true` the Mac's own screens are set to show it, which moves the desktop and every window onto it; the new screen then has `seen:true` and the real screens leave the list until it is removed. `x,y,pw,ph` are the arrangement in points.
- **Updates:** `{"cmd":"app"|"apk","app":""|"android"}` → `{size,sha256,app}` and, for `apk`, the file. The echoed `app` tells a new host from an old one that only knows the headset app.

- **Refusals:** a paused host answers any first line except an update with `{"error":"paused"}` and closes. A device whose session was ended at the Mac gets `{"ended":true,"error":"ended"}` on its next video connection for a few seconds, and must not reconnect by itself.

Older hosts ignore fields they do not know. Clients must check what came back (`nopointer`, the echoed `app`, whether `add` produced a new screen) and fall back.

## Things that are easy to get wrong

- Linux display ids are Hyprland monitor ids plus one, since 0 means the main display. Hyprland has no primary display: "main" is the output at 0,0 unless a viewer picked another. Hyprland 0.55+ is configured in Lua and only takes `hl.dsp.…` dispatchers; `dispatch()` in `displays_linux.go` detects which form works. `hl.dsp.dpms({})` toggles (turns screens off): always pass `action = "on"`.

- The released Mac host is `dev.unafk.host`, signed with the project's Developer ID (`.github/workflows/release-mac.yml`). A host built locally with the identity from `make-signing-identity.sh` is `dev.questremote.host`. Keep both as they are: the Mac's Screen Recording and Accessibility approvals, and whether a host will update itself, are tied to the id and the signer.
- The host runs AppKit on the main thread (`runUI`); the server runs in goroutines. The interface polls `goState` once a second and never holds Go state.
- The session frame and tag are windows titled `unafk session sign`; `unafk-capture` leaves windows with that title out of the picture. Rename one and the other must follow.
- Moving the desktop onto a fitted screen is done by mirroring the real screens onto the virtual one (`qrGather`), not by moving windows. Removing the virtual screen ends the mirroring first.
- Virtual screens are removed 45 s after the last viewer leaves (`viewerLeft` in `host/main.go`). Clients that want one ask again on connect. Leaving them behind strands the Mac's menu bar and windows on a screen nobody can see.
- A virtual screen's identity includes its size, because macOS remembers settings per monitor identity.
- Android reserves ⌘ shortcuts, so the phone app swaps Ctrl and ⌘ by default. Keyboards disagree about which key is Alt, so app shortcuts accept Ctrl with Alt or with Meta. A shortcut that is not recognised goes through to the computer, where Ctrl+⌘+Q locks a Mac.
- An attached monitor has its own sleep timer: the Presentation window needs `FLAG_KEEP_SCREEN_ON` too.
- In the Spatial SDK, `PixelDisplayOptions` is for media panels only; UI panels use `DpPerMeterDisplayOptions`. `PanelLayerAlpha` and `PanelQuadCylinderAnimation` are not in our dependencies.
- The phone's locale may format decimals with a comma. Build JSON with `toString`, never `String.format`.

## Working here

- Commit messages are conventional, scoped by part: `feat(host): …`, `fix(app): …`, `fix(android): …`, `docs: …`.
- Commit and push only when asked.
- The repository is public: keep keys, certificates, Tailscale addresses, machine names, device serials and paths under a home folder out of it. Read the diff for them before committing.
- Ask before installing on, or driving, a device or another computer. Never drive the headset's interface while it may be worn.
- When the host protocol, layout or behaviour changes, update this file and the README in the same change.
- User-facing text is plain and short: say what a thing does, in the user's words.
