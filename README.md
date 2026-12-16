# d8sleep

A Flutter app for controlling the two sides of an Eight Sleep Pod. Windows is the first target, followed by Android, iPhone and iPad.

## Updating a portable Windows installation

Close d8sleep and copy the new release over your portable folder. Merge folders and replace matching files. Avoid deleting or mirroring the destination. Releases exclude `config.jsonc` and ship an empty `data/` folder so your preferences, saved login and session history survive the update. On a fresh installation, d8sleep uses built-in defaults until you save a setting.

## Connect a Pod

On Windows, the default content area is 672 × 620 logical pixels. The app accounts for the title bar, display scaling and available desktop space. All five panels share the same height and scroll internally if needed.

At startup, d8sleep shows the version on the loading screen while it checks for a saved login. A successful restore opens Controls directly. Otherwise, sign in to the unofficial Eight Sleep API. If your account has several Pods, choose one and check its model and assigned side before applying changes. **Stay logged in** is checked by default. Clear it before signing in for an in-memory session. When enabled, d8sleep saves the refresh token, selected Pod and last successful sign-in time in `data/session.enc`. The access token stays in memory. The app never saves your password.

- After a connection failure, choose **Retry saved login**. A failed password attempt, rejected refresh or service outage leaves the saved login in place. If the service rotates the token, d8sleep saves the replacement immediately. Signing in to another account replaces the previous login only after the new Pod connects.
- **Sign out** deletes the saved login. Unchecking **Stay logged in** disables automatic sign-in and new saves while keeping any previous record. The optional idle timeout locks the app and requires a new sign-in, including after a restart. Neither action erases the token.
- The saved token expires after 30 days without a successful sign-in. Restoring the Pod successfully resets the clock. Token rotation, background reads and failures do not. The app checks at startup and once a minute while running. If the app is closed or suspended, cleanup occurs when it runs again. Older saved logins use the file's last modification time until the next successful sign-in. The service can revoke a token sooner.

Windows protects the file with the current user's DPAPI keys. Programs running as that Windows user may also be able to decrypt it. Use a separate Windows account on shared computers and lock the screen when away. Android uses a Keystore key, and iOS uses a device-only Keychain key. Moving to another device or OS generally requires signing in again. Keep personal files out of shared ZIPs.

- **Pod Controls** uses the Pod name when supplied by the API and falls back to the model. The ring shows the target and the smaller marker shows the reported current level. Slide to preview, then select **Apply to Pod** to send the target. Switching tabs cancels the preview. Power changes have a separate confirmation dialog. Turning on requests smart mode.
- **Status** shows Pod-wide details including the model, bed size, water, priming, temperature availability, connection, last contact, firmware and time zone where available. Select the refresh icon beside Pod hardware to update immediately. Active sessions refresh every minute when no change is pending. On HTTP 401 or 403, a read can renew once and retry once. Concurrent reads share renewal. Pod writes and sign-in submissions are never replayed. A write rechecks the side assignment and reads back the result. Check unconfirmed changes manually before retrying.
- **Charts** and **Summary** share the selected side and night. Choose a date or use the arrows to change nights. The tabs stay visible while long panels scroll.
- **Summary** shows the score, sleep duration, stage breakdown and nightly averages and ranges. Blank segments in the stage bar represent time out of bed. Use the sliders icon beside the sleep score to change or reset Deep, REM, Light and Awake colors independently of Charts.
- **Charts** shows the interactive timeline. All five indicators start selected, and the app remembers your choices. Select heart rate, HRV, bed temperature, respiratory rate or room temperature to compare readings over time. Each selected series uses its own scale. Hover, tap, drag or use the arrow keys to inspect local times and values. Use the sliders icon to change colors and display order without moving the chart. Chart temperatures use °F unless you select °C.
- **Settings** provides accent colors, estimated temperatures and three display modes. **System** follows the operating system and is the default for new installations. **Day** and **Night** keep a fixed appearance. Existing Day and Night preferences carry over. Both confirmation switches are enabled by default. With power confirmation disabled, tapping the power button immediately changes the selected side. With temperature confirmation disabled, releasing the slider sends the final level. The Settings footer shows the app version and links to the [GitHub repository](https://github.com/d73/d8sleep). Use **Account → Sign out** to end the session. The idle menu locks the app after inactivity. It does not turn off the Pod. The app saves display, idle and login preferences in `config.jsonc` beside the Windows executable or under private mobile app storage. Settings writes regenerate the file without comments.

## Storage and connectivity

On Windows the app first checks that the portable folder and its `data/` directory are writable. For read-only installations it uses a per-installation folder under `%LOCALAPPDATA%\d8sleep\installs` and shows its location at login and in Settings. Settings come from `config.jsonc` only. The app does not migrate `settings.json`. Sleep history remains available from the portable folder and earlier imports. Timestamps with offsets are normalized to UTC. Timestamps with no zone use the computer's local time. Invalid records produce a warning.

To override the public community OAuth client, set both `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` in the app's process environment before launching it. Both values apply to initial login and renewal. Flutter builds also support the same names via `--dart-define`. Values embedded in distributed builds are public. Never include private credentials in a release.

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

Keep each release in its own numbered folder under `releases/`. By default, each new folder contains only `d8sleep.exe`, `runtime/` and an empty `data/` directory. Add `-IncludeZip` only when a ZIP is explicitly requested. Git ignores release folders.

After building, run `pwsh -File tool/package-windows.ps1 -Release 014-name` with a new number and descriptive name. The script stages the executable, Flutter assets, DLLs and an empty `data/` directory. It rejects `config.jsonc` anywhere in the package and verifies the release files against the staging folder. For an alternate build path pass `-BuildDirectory build/windows/portable/runner/Release`. It refuses to replace an existing release.
