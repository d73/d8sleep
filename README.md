# d8sleep

A Flutter app for controlling the two sides of an Eight Sleep Pod. Windows is the first target, followed by Android, iPhone and iPad.

## Updating a portable Windows installation

Close d8sleep and copy the new release over your portable folder. Merge folders and replace matching files. Avoid deleting or mirroring the destination. Releases exclude `config.jsonc` and ship an empty `data/` folder so your preferences, saved login and session history survive the update. On a fresh installation, d8sleep uses built-in defaults until you save a setting.

## Connect a Pod

At startup, d8sleep shows a loading screen while it checks for a saved login. A successful restore opens Controls directly. Otherwise, sign in to the unofficial Eight Sleep API. If your account has several Pods, choose one and check its model and assigned side before applying changes. **Stay logged in** is checked by default. Clear it before signing in for an in-memory session. When enabled, d8sleep saves only the refresh token and selected Pod in `data/session.enc`. The access token stays in memory. The app never saves your password. Manual or idle sign-out clears the saved login. An expired or inaccessible session returns you to sign-in.

Windows protects the file with the current user's DPAPI keys. Android uses a Keystore key, and iOS uses a device-only Keychain key. Moving to another device or OS generally requires signing in again. Keep personal files out of shared ZIPs.

- **Pod Controls** uses the Pod name when supplied by the API and falls back to the model. The ring shows the target and the smaller marker shows the reported current level. Slide to preview, then select **Apply to Pod** to send the target. Switching tabs cancels the preview. Power changes have a separate confirmation dialog. Turning on requests smart mode.
- **Status** shows Pod-wide details including the model, bed size, water, priming, temperature availability, connection, last contact, firmware and time zone where available. The footer shows the last successful refresh in local time. Active sessions refresh every minute when no change is pending. A write rechecks the side assignment and reads back the result. Check unconfirmed changes manually before retrying.
- **Sessions** combines recent intervals with imported nights for the selected sleeper. Choose a date or use the arrows to change nights. With **Session charts** on, only the interactive timeline appears below the selectors. All five indicators start selected, and the app remembers your choices. Turn it off to see the sleep score, duration, stage breakdown and nightly averages and ranges instead. The sleep-stage bar follows the night in order. Blank segments represent time out of bed. Select heart rate, HRV, bed temperature, respiratory rate or room temperature to compare readings over time. Each selected series uses its own scale. Hover, tap, drag or use the arrow keys to inspect local times and values. Use the sliders icon to change colors and display order. Chart temperatures use °F unless you select °C.
- **Settings** provides the original accent colors, estimated temperatures and day/night modes. Session charts and both confirmation switches are enabled by default. With power confirmation disabled, tapping the power button immediately changes the selected side. With temperature confirmation disabled, releasing the slider sends the final level. The idle menu signs out of the native app after inactivity. It does not turn off the Pod. The app saves display, idle and login preferences in `config.jsonc` beside the Windows executable or under private mobile app storage. Settings writes regenerate the file without comments.

## Previous sessions

The Python application is preserved on `obsolete`. Its original JSON session records can be copied from `data/sessions` into the local `data/` folder. Windows also reads earlier imports from `%LOCALAPPDATA%\d8sleep\sessions`. Preserve the filenames. Each file is matched against the signed-in side and sleeper using the original filename digest. The app merges duplicate interval IDs and retains archived scores when a fresh interval lacks one. Recent online readings are merged in memory. Keep the local archive private and separate from redistributable builds.

## Development

Install Flutter stable and the toolchain for your target. Windows builds require Visual Studio with Desktop development with C++. Android builds require the Android SDK. iPhone and iPad builds require macOS and Xcode.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
```

For a Windows release, run `flutter build windows --release`. The native entry point loads `runtime/d8sleep_core.dll` in-process. Keep the complete `runtime/` folder with the executable.

## Read-only integration check

From a development checkout with an existing ignored `config/secrets/.env` containing `EIGHT_EMAIL` and `EIGHT_PASSWORD`, run `dart tool/check_pod.dart` after fetching dependencies. Add `--sessions` to verify the merged session counts. This diagnostic signs in and reports the availability of each reading without printing credentials or sending Pod commands. It also accepts optional `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` entries. The diagnostic and credential file are separate from the distributed app.

## Local Windows releases

Keep each release in its own numbered folder under `releases/`. Each folder contains one final ZIP and its extracted contents, with `d8sleep.exe` directly beside the ZIP. The folders are ignored by Git. The first three folders preserve the demo, classic and live builds. The tabbed app starts with `004-tabs`.

After building, run `pwsh -File tool/package-windows.ps1 -Release 009-name` with a new number and descriptive name. The script stages the executable, Flutter assets, DLLs and an empty `data/` directory. It rejects `config.jsonc` anywhere in the package and verifies the extracted files against the staging folder. For an alternate build path pass `-BuildDirectory build/windows/portable/runner/Release`. It refuses to replace an existing release.
