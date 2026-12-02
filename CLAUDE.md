# unafk

Remote desktop for your own computers over Tailscale: a headset app, a phone
app, and the host program they connect to. Working proof of concept.

## Layout

| Path | What it is |
| --- | --- |
| `host/` | The program on the computer being controlled. macOS only. Go, with Objective-C for displays and input. |
| `host/capture/` | `unafk-capture`, the helper the host starts per session: ScreenCaptureKit capture, VideoToolbox H.264, system audio. |
| `app/` | The headset app (Meta Quest). Kotlin. 2D windows (`StreamActivity`) and an immersive workspace on Meta Spatial SDK (`WorkspaceActivity`). |
| `android/` | The phone app. Kotlin, plain Android views. For a phone with a monitor, keyboard and mouse attached. |
| `shared/` | Android library both apps use: Tailscale sign-in and device list (`DevicesActivity`), the stream (`ScreenStream`), sound (`HostAudio`), self-update (`Updater`). |
| `tsbridge/` | Go library that runs a Tailscale node inside the apps (`tsnet`), built with gomobile into `app/libs/tsbridge.aar`. |
| `scripts/` | `build-host.sh`, `build-bridge.sh`, `publish-app.sh`, `make-signing-identity.sh`. |

## Building

```
. ./env.sh                                   # JDK, Android SDK, PATH (adb, javap)
./gradlew :app:assembleDebug :android:assembleDebug
scripts/build-host.sh                        # → build/unafk-host.app
scripts/publish-app.sh                       # offers both APKs through the host on this Mac
```

- APKs: `app/build/outputs/apk/debug/app-debug.apk`, `android/build/outputs/apk/debug/android-debug.apk`.
- The host is installed by replacing `/Applications/unafk-host.app` and reopening it. Its log is `~/Library/Logs/unafk-host.log`.
- Published APKs live in `~/Library/Application Support/unafk/` (`unafk-quest.apk`, `unafk-android.apk`). Each app's **Update app** button fetches from any reachable host.
- A library module cannot embed a local AAR: `:shared` uses `compileOnly` for `tsbridge.aar`, each app uses `implementation`.
- Bump `versionCode`/`versionName` in the app's `build.gradle.kts` with each build that goes to a device; the version is shown on the device list.
- There are no automated tests. App logs: `adb logcat -s unafk`.

## Host protocol (TCP 47800, tailnet only)

The first JSON line of a connection decides what it is.

- **Video:** `{"h","fps","kbps","display","cursor"}` → one header line `{"w","h","fps","display","screen","control","nopointer"}`, then H.264 Annex B. `cursor:false` leaves the pointer out of the picture; the header says `nopointer:true` when it did.
- **Input**, as lines on the same connection: `{"t":"m","x","y"}` move, `b` button, `s` scroll, `k` key, `u` text. `x`,`y` are 0–1 across the streamed display; outside that range is allowed during a drag.
- **Sound:** `{"audio":true}` → 48 kHz stereo 16-bit PCM.
- **Screens:** `{"cmd":"displays"|"add"|"remove"|"main", ...}` → `{"displays":[{id,name,w,h,main,virtual,x,y}]}`. `add` creates a virtual screen of `w`×`h`.
- **Updates:** `{"cmd":"app"|"apk","app":""|"android"}` → `{size,sha256,app}` and, for `apk`, the file. The echoed `app` tells a new host from an old one that only knows the headset app.

Older hosts ignore fields they do not know. Clients must check what came back (`nopointer`, the echoed `app`, whether `add` produced a new screen) and fall back.

## Things that are easy to get wrong

- Virtual screens are removed 45 s after the last viewer leaves (`viewerLeft` in `host/main.go`). Clients that want one ask again on connect. Leaving them behind strands the Mac's menu bar and windows on a screen nobody can see.
- A virtual screen's identity includes its size, because macOS remembers settings per monitor identity.
- Android reserves ⌘ shortcuts, so the phone app swaps Ctrl and ⌘ by default. Keyboards disagree about which key is Alt, so app shortcuts accept Ctrl with Alt or with Meta. A shortcut that is not recognised goes through to the computer, where Ctrl+⌘+Q locks a Mac.
- An attached monitor has its own sleep timer: the Presentation window needs `FLAG_KEEP_SCREEN_ON` too.
- In the Spatial SDK, `PixelDisplayOptions` is for media panels only; UI panels use `DpPerMeterDisplayOptions`. `PanelLayerAlpha` and `PanelQuadCylinderAnimation` are not in our dependencies.
- The phone's locale may format decimals with a comma. Build JSON with `toString`, never `String.format`.

## Working here

- Commit and push only when asked. The repository is private.
- Ask before installing on, or driving, a device or another computer. Never drive the headset's interface while it may be worn.
- Report what was actually tested and on which device. Much of this code has only ever been compiled.
- User-facing text is plain and short: say what a thing does, in the user's words.
