# Contributing to unafk

Thanks for helping. unafk is remote desktop for your own computers over
Tailscale: a host on the computer you want to reach, and apps for an Android
phone and a Meta Quest headset that connect to it. It is a working proof of
concept, so expect rough edges.

## The parts

| Path | What it is |
| --- | --- |
| `host/` | The program on the computer being controlled. Go. On macOS it adds Objective-C for displays, input and the menu bar. On Linux it runs under Hyprland (`*_linux.go`) with no interface of its own. |
| `host/capture/` | `unafk-capture`, the macOS helper that captures the screen and sound and encodes H.264. |
| `app/` | The Meta Quest headset app. Kotlin, with Meta Spatial SDK for the immersive workspace. |
| `android/` | The phone app. Kotlin, plain Android views. |
| `shared/` | Android library both apps use: Tailscale sign-in, the device list, the stream, sound and self-update. |
| `tsbridge/` | Go library that runs a Tailscale node inside the apps, built with gomobile into `app/libs/tsbridge.aar`. |
| `scripts/` | Build and install scripts. |

The host protocol is described in the [README](README.md#protocol).

If you work with a coding agent, [AGENTS.md](AGENTS.md) is written for it:
the layout, build commands, the protocol in detail, and the things that are
easy to get wrong. It is worth reading yourself too.

## Building

### The apps

You need Go with `gomobile` and `gobind`, JDK 21, and the Android SDK with an
NDK. `env.sh` sets the tool locations; its defaults suit Homebrew on an
Apple-silicon Mac, so set `JAVA_HOME`, `ANDROID_HOME` or `ANDROID_NDK_HOME`
first if yours are elsewhere.

```bash
. ./env.sh
./scripts/build-bridge.sh       # once, and after changing tsbridge/
./gradlew :android:assembleDebug :app:assembleDebug
```

The APKs end up in `android/build/outputs/apk/debug/` and
`app/build/outputs/apk/debug/`. Install them with `adb install -r <apk>`.
Bump `versionCode` and `versionName` in the app's `build.gradle.kts` for any
build that goes to a device; the version shows on the device list.

### The macOS host

Builds only on a Mac (it needs cgo and the Xcode command line tools).

```bash
./scripts/make-signing-identity.sh   # once per Mac, so approvals survive rebuilds
./scripts/build-host.sh              # builds build/unafk-host.app
```

Replace `/Applications/unafk-host.app` with the new build and open it. It logs
to `~/Library/Logs/unafk-host.log`.

### The Linux host

Needs Hyprland, Tailscale, `gpu-screen-recorder` (video), `parec` (sound),
`wtype` (text), optionally `wf-recorder` (virtual screens), and write access
to `/dev/uinput`.

```bash
./scripts/install-host-linux.sh
```

This builds `~/.local/bin/unafk-host` and runs it as the systemd user service
`unafk-host`. Logs: `journalctl --user -u unafk-host`.

### Before you open a pull request

- Host: `go vet ./...` and `go build` in `host/` on the platform you changed.
- Apps: `./gradlew :app:assembleDebug :android:assembleDebug`.

## Testing

There are no automated tests. In your pull request, say what you tried by hand
and on what: for example "Pixel 8, Android 15, against a macOS 14 host over a
direct connection". If you only compiled it, say that too.

App logs: `adb logcat -s GoLog unafk`. More tips are under
[Debugging](README.md#debugging) in the README.

## Commit messages

Use [conventional commits](https://www.conventionalcommits.org), with the part
you changed as the scope:

```
feat(host): add a virtual screen per viewer
fix(app): keep the stream when the headset wakes
fix(android): swap Ctrl and Cmd on external keyboards
docs: explain the Linux host setup
```

Keep one change per pull request where you can.

## Keep private things out

This repository is public. Do not commit signing keys or certificates,
Tailscale addresses or machine names, device serial numbers, auth keys, or
paths under your own home folder. `signing/` is git-ignored for this reason.
Read your diff for these before you push.

## Reporting bugs

Open an issue on GitHub. Include:

- what you did, what you expected, and what happened;
- the host's platform and version (macOS or Linux/Hyprland) and the app
  (phone or headset) with the version from its device list;
- whether the connection was direct or relayed, if you know;
- relevant log lines from the host log and `adb logcat -s GoLog unafk`, with
  addresses and names removed.

For a security problem, please do not open a public issue. Report it
privately from the repository's **Security** tab on GitHub instead.

## Licence

unafk is under the MIT License, see [LICENSE](LICENSE). By contributing you
agree that your work is released under the same licence.
