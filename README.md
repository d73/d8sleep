# d8sleep

d8sleep is a Flutter app for controlling each side of an Eight Sleep Pod and reviewing sleep sessions. It connects directly to the unofficial Eight Sleep API. On Android, sign in directly and choose your Pod if prompted. Use the bottom tabs to switch views. In Controls, select a powered side and tap the slider or release it after dragging to send the temperature immediately. There is no Apply step on Android. Keep the app open for live readings.

**[Read the user guide](docs/user-guide.md)** · [Settings](docs/user-guide.md#settings) · [Saved login](docs/user-guide.md#saved-login) · [Import history](docs/user-guide.md#import-history) · [Troubleshooting](docs/user-guide.md#troubleshooting)

## Quick start on Windows

1. Copy the complete unpacked release into a writable folder. Keep `d8sleep.exe`, `runtime/` and `data/` together.
2. Run `d8sleep.exe` and sign in with your Eight Sleep account. Choose a Pod if prompted.
3. Select a side in **Controls**. With the side on, move the slider and select **Apply to Pod**. Open **Status** for hardware and connection details.
4. Open **Charts** to inspect readings over time or **Summary** for sleep stages and nightly averages.

To update, close d8sleep and copy the new release over the existing folder. Merge folders and replace matching files. Keep your existing `config.jsonc` and `data/` contents. See [installation and updates](docs/user-guide.md#install-or-update).

## Storage and connectivity

| Path in a Windows installation | Contents |
| --- | --- |
| `d8sleep.exe` and `runtime/` | Native launcher, Flutter engine, libraries and app assets |
| `config.jsonc` | Display, chart, confirmation, idle and login preferences. Settings writes regenerate the file without comments. |
| `data/session.enc` | Encrypted saved login, selected Pod and last successful sign-in time |
| `data/*.json` | Imported sleep records with their original filenames |

On Windows the app first checks that the portable folder and its `data/` directory are writable. For read-only installations it uses a per-installation folder under `%LOCALAPPDATA%\d8sleep\installs` and shows its location at login and in Settings. Settings come from `config.jsonc` only. The app does not migrate `settings.json`. Sleep history remains available from the portable folder and earlier imports. Timestamps with offsets are normalized to UTC. Timestamps with no zone use the computer's local time. Invalid records produce a warning.

Windows protects `data/session.enc` with the current user's DPAPI keys. Programs running as that Windows user may also be able to decrypt it. Use a separate Windows account on shared computers and lock the screen when away. Android uses a Keystore key, and iOS uses a device-only Keychain key. Moving to another device or OS generally requires signing in again. Keep personal files out of shared ZIPs.

To override the public community OAuth client, set both `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` in the app's process environment before launching it. Both values apply to initial login and renewal. Flutter builds also support the same names via `--dart-define`. Values embedded in distributed builds are public. Never include private credentials in a release.

## Previous app and local data

The [obsolete branch](https://github.com/d73/d8sleep/tree/obsolete) preserves the Python web app. See [Import history](docs/user-guide.md#import-history) to use its session files with the Flutter app.

Some development checkouts also have a local `.legacy/` copy of the old app. Git and the Dart analyzer ignore it. The Flutter app and release process do not need it.

**Check for directory junctions before cleaning up.** In the original Windows checkout, `.legacy\data` points to the checkout's `data` directory. Deleting files through that junction deletes the originals. The junction provides no backup.

## Architecture

`lib/app.dart` connects the screens to shared settings, storage and a factory that creates a fresh API client for each sign-in flow. Tests can supply an HTTP client and temporary storage without contacting a Pod.

| Location | Responsibility |
| --- | --- |
| `lib/screens/` and `lib/widgets/` | Render the UI, collect input and show dialogs. Charts and Summary share a session picker and render separate views. |
| `lib/controllers/auth_controller.dart` | Manage startup, sign-in, Pod selection and the option to remember a login. |
| `lib/controllers/dashboard_controller.dart` | Track the selected side, pending level, idle timeout and sign-out. |
| `lib/services/` | Handle the Eight Sleep API, authentication, active Pod session, local history, settings and encrypted login storage. |
| `lib/models/` | Define Pod readings, nights, side settings and chart preferences. |

After sign-in, `AuthService` transfers the API client to `PodSession`. The session pauses polling during confirmation, while a level preview is pending or while the app is in the background. Sign-out disposes the session before deleting the saved login. The Windows launcher allows one instance per installation folder to keep simultaneous processes from overwriting the same files.

## Development

Set the version in `pubspec.yaml`. Flutter supplies `FLUTTER_BUILD_NAME` to the loading screen and Settings, and the Windows executable includes the build number.

The Windows content area defaults to 672 × 620 logical pixels. The app accounts for the title bar, display scaling and available desktop space. All five panels share the same height and scroll internally if needed.

Pod status refreshes every minute while signed in on Windows, including when minimized or unfocused. Mobile polling requires the app to be active. Polling pauses during temperature previews and power confirmations. Temporary connection failures retry on the next poll. Saved login expiry is checked only at sign-in. On HTTP 401 or 403, a read can renew once and retry once. Concurrent reads share renewal. Pod writes and sign-in submissions are never replayed. A write rechecks the side assignment and reads back the result.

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

After building, run `pwsh -File tool/package-windows.ps1 -Release name` with a descriptive name. The script reads the build number from d8sleep.exe and prefixes the folder name automatically. A supplied numeric prefix must match the build. The script stages the executable, Flutter assets, DLLs and an empty `data/` directory. It rejects `config.jsonc` anywhere in the package and verifies the release files against the staging folder. For an alternate build path pass `-BuildDirectory build/windows/portable/runner/Release`. It refuses to replace an existing release.
