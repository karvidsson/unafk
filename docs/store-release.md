# Android store release

The phone app has two distribution flavors with the same package name and
signing identity. `direct` keeps updates from your host. `play` updates through
Google Play only; it has no package-install permissions, update receiver or
APK installer implementation. Quest continues to use the direct shared library.

The Android client targets API 36 and keeps Android 10 (API 29) as its minimum.
Install Android SDK platform 36 and build-tools 36.0.0 before building.
The current native library is arm64 only; this does not add x86 Chromebook support.

## Build

Set `UNAFK_KEYSTORE`, `UNAFK_KEYSTORE_PASSWORD` and optionally `UNAFK_KEY_ALIAS`
in your local environment. Use the existing release key; do not generate a new
key when updating an installed app. Never commit keystore files or passwords.

```sh
scripts/build-play.sh
# Also verify the existing distribution paths:
. ./env.sh
./gradlew :android:assembleDirectDebug :app:assembleDebug
```

`build/play-release/` contains the signed AAB, a QA APK, signature information
and checksums. The APK is for local testing; upload the AAB to Google Play.

## Before submission

- Check the final manifest for target/minimum SDK and the absence of
  `REQUEST_INSTALL_PACKAGES`, `UPDATE_PACKAGES_WITHOUT_USER_ACTION` and the
  updater receiver. Inspect the final package, not just its source manifest.
- Validate the AAB with Google's bundletool and verify native 16 KB alignment.
- Test sign-in, approval after sleep/resume, a real remote session, input,
  audio, disconnect/reconnect, external display handling and supported Android
  versions. A build or sign-in screenshot is not an end-to-end pass.
- Keep the public privacy page and in-app link working. Account/device data
  and diagnostics handled by the embedded Tailscale SDK must be considered in
  the Play Data safety form; do not declare that no data is collected merely
  because unafk has no analytics backend.
- Configure Play App Signing with the existing app signing key when retaining
  compatibility with direct installations. Verify both certificates before
  enabling distribution; an upload-key certificate alone is not proof.
- Complete the account's required test track and provide usable review access.
  For affected new personal accounts, the closed test requires 12 real testers
  opted in for 14 continuous days before applying for production access.
- Store review, purchases and cross-store entitlements are separate from a
  successful upload. Record the actual track, version code and review result.

The Mac viewer and Quest store submission each need their own verification;
this Android build does not certify either of them.
