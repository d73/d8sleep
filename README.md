# d8sleep

A Flutter app for controlling the two sides of an Eight Sleep Pod. Windows is the first target, followed by Android, iPhone and iPad.

## Connect a Pod

Sign in directly to the unofficial Eight Sleep API. If your account has several Pods, choose one and check its model and assigned side before applying changes. The app keeps the access token in memory and does not save the password. If access expires, sign out and sign in again.

- **Pod Controls** uses the detected model name. The ring shows the target and the smaller marker shows the reported current level. Slide to preview, then select **Apply to Pod** to send the target. Switching tabs cancels the preview. Confirm power changes separately. Turning on requests smart mode.
- **Status** shows connectivity, water status, mode, power and levels. Active sessions refresh every minute when no change is pending. A write rechecks the side assignment and reads back the result. Check unconfirmed changes manually before retrying.
- **Sessions** combines recent intervals with imported nights for the selected sleeper. Choose a date or use the arrows to view the sleep score, stage durations and nightly averages and ranges when available. Timestamps use local time.
- **Settings** provides the original accent colors, estimated temperatures and day/night modes. The idle menu signs out of the native app after inactivity. It does not turn off the Pod. Windows saves display and idle preferences in `%LOCALAPPDATA%\d8sleep\settings.json`.

## Previous sessions

The Python application is preserved on `obsolete`. Its original JSON session records can be copied from `data/sessions` to `%LOCALAPPDATA%\d8sleep\sessions` on Windows. Preserve the filenames. Each file is matched against the signed-in side and sleeper using the original filename digest. The app merges duplicate interval IDs and retains archived scores when a fresh interval lacks one. Recent online readings are merged in memory. Keep the local archive private and separate from redistributable builds.

## Development

Install Flutter stable and the toolchain for your target. Windows builds require Visual Studio with Desktop development with C++. Android builds require the Android SDK. iPhone and iPad builds require macOS and Xcode.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
```

For a Windows release, run `flutter build windows --release`. Keep the executable, DLLs and data directory together under `build/windows/x64/runner/Release`. A portable ZIP will also need the required Visual C++ runtime libraries. The executable alone is insufficient.

## Read-only integration check

From a development checkout with an existing ignored `config/secrets/.env` containing `EIGHT_EMAIL` and `EIGHT_PASSWORD`, run `dart tool/check_pod.dart` after fetching dependencies. Add `--sessions` to verify the merged session counts. This diagnostic signs in and reports the availability of each reading without printing credentials or sending Pod commands. It also accepts optional `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` entries. The diagnostic and credential file are separate from the distributed app.

## Local Windows releases

Keep each release in its own numbered folder under `releases/`. Each folder contains one final ZIP and its extracted contents, with `d8sleep.exe` directly beside the ZIP. The folders are ignored by Git. The first three folders preserve the demo, classic and live builds. The tabbed app starts with `004-tabs`.

After building and including the runtime DLLs, run `pwsh -File tool/package-windows.ps1 -Release 005-name` with a new number and descriptive name. The script checks the build contents, packages the app, extracts it and verifies the files. It refuses to replace an existing release.
