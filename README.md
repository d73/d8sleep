# d8sleep

A small, local-network web app for controlling an Eight Sleep Pod's heating level from a computer or phone. Uses the unofficial Eight Sleep API; compatibility can change without notice.

## Run

Requires Python 3.10 or newer. Create `config/secrets/.env` using `config/examples/credentials.example`.

```text
EIGHT_EMAIL=
EIGHT_PASSWORD=
```

On Windows, double-click **d8sleep.vbs** or run `pod.bat ui` to start the dashboard and open it from one command. The dashboard listens only on this computer. If the configured port is busy, d8sleep uses an available port. It reopens the same desktop server when it's still active and stops about 90 seconds after the last page stops sending heartbeats. The desktop launcher opens an installed d8sleep app when its browser profile and origin match the listener. Otherwise it opens the verified address in your default browser.

### Home network access

Run `start.bat` from this folder to start the app in the background, `stop.bat` to stop that instance, or `restart.bat` to restart it. All three return to the command prompt. Alternatively run `python -m src.server` in a terminal and stop it with Ctrl+C. Open http://localhost:8787 on the host computer. On a phone on the same trusted home network, open `http://<computer-LAN-IP>:8787`. Allow Python through the Windows firewall for private networks if needed. The host must remain running.

The server and Windows launcher use an explicit process `PORT` first, then the optional integer `port` in `config/server.json`, then a legacy dotenv `PORT`, and finally 8787. Ports must be between 1 and 65535. To use a lower-priority setting, remove the higher-priority setting. An explicitly empty process `PORT` is an error. The Windows launcher uses the checkout's Python runtime to read `config/server.json` when no process override is set, even if the server is already running.

Settings → Stop when idle defaults to Never. You can select a timeout or enter 5–1440 minutes; the server stops after that long without an active browser page or request. Open pages send periodic heartbeats, including in background tabs, though browsers or devices that suspend a tab may stop sending them. Change the setting from the host computer. After an idle shutdown, run `start.bat` to resume home network access.

Account credentials and tokens remain on the server and CLI host. The app uses HTTP and permits anyone on the trusted home network who can reach it to control the Pod. Use it on your trusted home network. Add the optional `EIGHT_CLIENT_ID` and `EIGHT_CLIENT_SECRET` to the same credentials file to override the community client's public values. The app ignores inherited Eight Sleep variables, and Git ignores `config/secrets/`.

The web control and CLI use the app-style -10 to +10 scale; each step maps to 10 units on the unofficial API scale (-100 to +100). Non-integer readings are displayed without rounding away the reported value. The API reports device and target **levels**, not a verified thermometer reading. The degree estimate uses a community mapping and may not match the actual bed temperature. The app does not change alarm, base, or sleep-stage settings. Dual-side control depends on which user IDs the account can access.

The home network launcher stores its PID in `data/d8sleep.pid`. The desktop server publishes its PID and port to `data/d8sleep-desktop.json` while it runs. Active and rotated server logs live in `data/logs/`. Chart and idle preferences live in `config/prefs.json` and `config/idle.json`. The app checks for older settings and dotenv files on startup and uses the legacy credentials file as a fallback during migration. On Windows the launcher also moves an old-only PID file before starting or stopping the server.

## Optional app window on Windows

Open the desktop dashboard using the verified 127.0.0.1 address in Edge or Chrome. In the browser menu, look for **Install d8sleep**. In Edge, check **Apps**. In Chrome, check **Cast, save, and share**.

From this folder, run the following once to enable backend startup from the installed desktop and Windows Start menu shortcuts:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-pwa-launcher.ps1
```

Open **d8sleep** from either shortcut. The launcher starts the desktop server in the background if needed. The installed app is eligible when it matches the verified desktop origin. An app installed via localhost or on a port currently in use opens the verified desktop address in your default browser instead. Run the command again to migrate shortcuts configured by an older version, or if the browser recreates them after an update or reinstall. To restore the browser's original shortcut targets, append `-Restore` to the command.

The shortcut installer currently uses `launch-pwa.vbs`. You can use these shortcuts without Visual Studio. The [native splash screen release plan](scripts/native-launcher/README.md#planned-distribution) calls for the installer to download the matching Windows executable automatically from GitHub Releases. The current installer does not download it.

## Sleep session archive

When the app fetches sleep sessions for a side, it saves each identifiable interval returned by Eight Sleep as a separate JSON file in `data/sessions/`, including intervals older than the 14 shown in the dashboard. Select each side in the app to fetch and archive that side. File names include the side, original start time in UTC and a unique suffix; if Eight Sleep later corrects the start time, the contents update but the original file name stays. Each file contains `side`, the original `interval` object (including fields the dashboard does not currently display), and the daily `score` when available for a displayed main session. Sessions beyond the 14 most recent are archived without a score unless one was saved previously. A repeated fetch updates the same file; a temporary score-fetch failure does not erase a previously saved score. The archive grows as the app fetches sessions; it is not a complete historical backfill beyond what the upstream intervals endpoint returns. An archive write failure is logged and does not stop live data from loading.

These files contain sensitive sleep data and may include identifiers present in the upstream response. They remain on this computer, are not served as raw archive files by the app, and `data/` is ignored by Git. Protect or back up this folder as you would other health records.

## Command line

Run `pod.bat` from a Windows command prompt. To use the commands below from any directory, add this folder to `PATH` or put a symbolic link to `pod.bat` in a folder already on `PATH`. You can also invoke `pod.bat` by its full path from any directory.

```bat
pod.bat left on
pod.bat left -5
pod.bat off
pod.bat left off
pod.bat status
pod.bat ui
pod.bat left -5 ui
pod.bat ui status
```

`ui` opens the desktop dashboard. Use it alone or put it anywhere in a power, level, or status command. A combined command runs the Pod action first, then attempts to open the dashboard even if the action fails. It returns a nonzero exit code if either step fails.

The optional side comes first. Use `left`, `right`, or `solo` to target one side. Bare `pod.bat off` sends an off request to every discovered side. If a request fails, the command reports that side, attempts the remaining sides, and exits nonzero. It also exits nonzero when it discovers zero sides.

For `on` and level commands, you may omit the side when the account has one assigned side. A level is a whole number from -10 to +10 (for example `pod.bat left -5`). The level command first requests that the side turn on, then sets the target level, reporting each request. An accepted request does not independently verify the Pod's physical state. The CLI connects directly using the same `config/secrets/.env` credentials, works without the web app, and returns a nonzero exit code on failure. For other systems, use `python -m src.pod` with the same arguments.

`pod.bat status` reports each available side, for example `left: on 6/10 (current/target)`. Levels are on the -10 to +10 app scale; `?` means a reading is unavailable. Use `pod.bat left status` to show one side. The current level is a reported device level, not a measured temperature.

## Test

`python -m unittest discover -s tests -v`

API behavior informed by https://github.com/lukas-clarke/pyEight and https://github.com/lukas-clarke/eight_sleep. Verify against your own device before relying on the app: no live hardware is used by the automated tests.
