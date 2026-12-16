# d8sleep

A Flutter app for controlling the two sides of an Eight Sleep Pod. Windows is the first target, followed by Android, iPhone and iPad.

## Connect a Pod

The app opens in **Demo mode**. Choose **Sign in to Eight Sleep** to connect directly to the unofficial Eight Sleep API. The app keeps the session token in memory and does not save the password. Sign out to return to demo mode. If access expires, sign out and sign in again.

If the account has multiple Pods, choose the device number and verify its model and assigned side before making changes. The status panel shows the reported mode, device model and water status when available. Readings refresh every minute while the app is active and idle. Use the refresh button to check immediately.

- The ring shows the target. The small marker shows the reported current level. The gear opens display preferences. Degree values are estimates.
- Move the slider to preview a target. **Apply to Pod** sends the change to the selected side. Cancel discards it.
- Tap **On** or **Off** and confirm to change power. Turning on requests smart mode.
- Before writing, the app checks the assignment again. It reads back the result and does not retry a write automatically. If the change is unconfirmed, refresh and verify the Pod before trying again.

The previous Python application is on the `obsolete` branch. The Flutter app does not load its password file or sleep history. Session charts are pending.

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

From a development checkout with an existing ignored `config/secrets/.env` containing `EIGHT_EMAIL` and `EIGHT_PASSWORD`, run `dart tool/check_pod.dart` after fetching dependencies. This diagnostic signs in and reports the availability of each reading without printing credentials or sending Pod commands. It also accepts optional `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` entries. The diagnostic and credential file are separate from the distributed app.
