# Native d8sleep splash

Build with Visual Studio 2022 17.14, MSVC x64 tools 14.44.35207 and Windows SDK 10.0.26100.0. From the checkout, run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-native-launcher.ps1 -OutputDirectory <scratch-directory>
```

The build script writes the x64 GUI executable and intermediate object to that directory. Keep both out of version control. For testing, place `d8sleep-splash.exe` beside `app-control.ps1` in a disposable checkout and point an isolated shortcut at the executable.

The native shortcut preserves the previous shim's two Base64 selection fields in the same order when both exist. The executable passes them as separate inputs to the controller, which still validates the installed browser, profile, app identity and actual loopback origin. A shortcut without valid paired fields uses ordinary controller discovery. The splash itself never launches the browser.

The splash's Close button, Escape and Alt+F4 dismiss it. The hidden controller owns the server and browser. It accepts a launch-bound acknowledgment from a visible document after two frames, then sends the fixed success message over the native splash’s anonymous pipe. The writer is separate from standard I/O. Before spawning anything, the controller removes its process-local handle value from the environment and disables handle inheritance. The splash requires the complete message, EOF and a successful controller exit. The page acknowledgment establishes a visible document render. It cannot measure monitor or compositor presentation. If acknowledgment never arrives, the splash shows a sanitized error.

Treat changes to installed shortcuts as a separate release step. Verify the same isolated revision first with the tests and screenshots in the Job handoff.
