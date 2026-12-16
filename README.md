# d8sleep

A Flutter app for controlling the two sides of an Eight Sleep Pod. Windows is the first target, followed by Android, iPhone and iPad.

## Current status

The dashboard runs in **demo mode**. Choose Left or Right to control that side. The ring and slider show the target from −10 to +10. The smaller marker and “Currently at” label show a fixed sample level. Open the gear for accent colors, estimated degrees and day or night mode. Switching a side off preserves its target. Restarting the app resets both sides. The app does not sign in, read your sleep history or send commands to a Pod.

The previous Python and web application is preserved on the `obsolete` branch. Its local settings, credentials and history are separate from this app.

## Development

Install Flutter stable and the toolchain for your target. Windows builds require Visual Studio with Desktop development with C++. Android builds require the Android SDK. iPhone and iPad builds require macOS and Xcode.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
```

For a Windows release, run `flutter build windows --release`. Keep the executable, DLLs and data directory together under `build/windows/x64/runner/Release`. A portable ZIP will also need the required Visual C++ runtime libraries. The executable alone is insufficient.

## Next steps

- Add a shared Dart API client with platform-backed credential storage and explicit device and side selection.
- Verify reported levels and power state against a live Pod before enabling writes.
- Add session history and charts, then validate the shared controls on Android and Apple devices.
