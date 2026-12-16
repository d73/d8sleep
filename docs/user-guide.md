# d8sleep user guide

[Install or update](#install-or-update) · [Control the Pod](#control-the-pod) · [Review a night](#review-a-night) · [Settings](#settings) · [Saved login](#saved-login) · [Import history](#import-history) · [Troubleshooting](#troubleshooting)

## Install or update

You need an Eight Sleep account with access to a Pod and an internet connection. d8sleep uses the unofficial Eight Sleep API. Changes to the service can affect sign-in, readings and controls.

**First installation on Windows**

1. Copy the entire unpacked release into a writable folder, such as `Documents\d8sleep`. Keep `runtime` beside `d8sleep.exe`.
2. Run **d8sleep.exe**. The loading screen shows the version while d8sleep checks for a saved login.
3. Enter your Eight Sleep email and password. Leave **Stay logged in** checked to reopen the app without entering your password. On a shared computer, clear it first.
4. If you have several Pods, choose one. Verify the Pod in **Status** and select the correct side in **Controls** before sending a change.

**Updating an existing installation**

Close d8sleep. Copy the new release contents into your existing folder. Merge folders and replace matching files. Keep the existing `config.jsonc` and `data` contents. A release omits the config file and includes an empty data folder. Deleting the destination first or using a mirror operation can erase your preferences and history.

Reopen the app and check the version at the bottom left of **Settings**.

## Control the Pod

The first tab uses your Pod's name when available and falls back to its model.

1. Select **Left** or **Right**. The same selection determines whose sessions you see in Charts and Summary.
2. If the side is off, use the power button and confirm. Turning it on requests smart mode.
3. Move the slider from **−10** (coolest) to **+10** (warmest). The ring shows the target level. The small marker shows the current level when the Pod reports it.
4. Choose **Apply to Pod** to send the change. **Cancel** or switching tabs discards the preview.

These steps assume both confirmation settings are on. If you disable them, tapping power or releasing the slider sends the corresponding change immediately.

### Check the connection

Open **Status** for Pod-wide information such as water status, priming, bed size, firmware, time zone and last contact. Available fields depend on the Pod. Select the refresh icon beside **Pod hardware** for a fresh reading.

While the app is active, it normally refreshes Pod status every minute. A pending change or confirmation pauses automatic refresh. **Stale** means the last read failed and the displayed values may be old. **Offline** means the service reports the Pod is disconnected. Refresh successfully before trying to change a setting.

## Review a night

Choose the side in **Controls**, then open **Charts** or **Summary**. Select a session by date or use the arrows to move to an older or newer session. Switch between these tabs to examine the same night. Use **Refresh sessions** to reload history for that side.

### Charts

Select an indicator to hide or show its line. All five start visible. Hover, tap, drag or use the arrow keys to inspect readings at a local time.

| Indicator | Reading |
| --- | --- |
| Heart Rate | Beats per minute |
| HRV | Heart rate variability in milliseconds |
| Bed Temp | Bed temperature |
| Resp Rate | Breaths per minute |
| Room Temp | Room temperature |

**Each line has its own scale.** A higher line does not mean a larger value than another line. To compare heart rate and room temperature, for example, look at when they rise or fall and inspect the values at those times.

Open **Chart colors and order** using the sliders icon to change line colors or rearrange indicators. d8sleep remembers your choices.

### Summary

Review the sleep score, time asleep, and time and percentage in each stage. Gaps in the stage bar represent time out of bed. The table below shows the average, minimum and maximum for each available reading.

Use **Sleep stage colors** beside the score to customize or reset **Deep**, **REM**, **Light** and **Awake**. These colors apply only to Summary.

## Settings

| Setting | Default | Effect |
| --- | --- | --- |
| Temperature | Off | Shows estimated temperatures on Controls when you select °C or °F. Off hides the estimate. Charts and Summary use °F unless you choose °C. |
| Display mode | System | Follows the operating system. Choose Day or Night for a fixed theme. |
| Confirm before turning Pod on or off | On | Asks before changing power for the selected side. |
| Confirm temperature changes | On | Lets you preview the level before applying it. |
| Sign out when idle | Never | Choose 5, 15, 30 or 60 minutes, or enter a custom value from 5 to 1,440 minutes. |

Use the color swatches to change the app accent. **Account → Sign out** ends your session and deletes the saved login. Signing out leaves the Pod running at its current settings.

## Saved login

**Stay logged in** is checked by default. d8sleep saves the refresh token, selected Pod and last successful sign-in time in `data/session.enc`. The access token stays in memory. The app never saves your password.

| Event | What happens to the saved login |
| --- | --- |
| Sign-in or automatic restore succeeds | The 30-day period starts again. |
| A connection fails, a password is rejected or a token refresh fails | The existing login remains available. Select **Retry saved login** when the connection is back. |
| The service replaces the token during use | The replacement is saved without restarting the 30 days. |
| You sign out, the idle timeout expires or you uncheck **Stay logged in** | The app deletes the saved login immediately. Checking the box again requires a successful sign-in to save a new login. |
| At least 30 days have elapsed since the last successful sign-in | The next saved sign-in attempt deletes the expired login before contacting Eight Sleep. An open session can continue past day 30. |

The 30-day check runs only when using a saved login. The service can revoke a token sooner. Older records without a sign-in timestamp use the file's modification time.

To switch accounts, sign out in **Settings** and enter the other account's credentials. If you leave **Stay logged in** unchecked, the new session lasts only while the app is open.

## Import history

To bring sleep records over from the previous Python app on Windows, close d8sleep and copy the original session **JSON files** from the old `data/sessions` folder directly into the new `data` folder.

- Keep the original filenames. The app checks the side and sleeper using the filename and record contents.
- Leave `session.enc` alone. It contains the saved login.
- Reopen d8sleep, select the matching side and open **Summary**. Use the date selector to check an older night.

d8sleep also reads earlier imports from `%LOCALAPPDATA%\d8sleep\sessions`. It combines duplicate session IDs and keeps an archived score when the online record lacks one. Recent online readings are merged in memory. Keep a backup of the original archive.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| The app fails to start after copying it | Copy the complete release again, including the contents of `runtime`. |
| Windows says d8sleep is already running | Switch to the existing window. Each installation folder can run one copy at a time. |
| Eight Sleep is unreachable | Check your connection and choose **Retry saved login** if offered. Leave **Stay logged in** checked to retain the saved login. |
| The slider is disabled | Check that the selected side is on, then refresh **Status**. The app needs a current target and power reading. |
| A change is unconfirmed | Refresh **Status** and check the selected side in **Controls** before retrying. The Pod may already have received the command. |
| A night is missing | Verify the selected side, refresh sessions and check the original archive filenames. A warning may indicate unreadable records or invalid timestamps. |
| Settings do not persist | Check for a storage notice in **Settings**. On Windows, a read-only installation uses a separate folder under `%LOCALAPPDATA%\d8sleep\installs` when available. |
| A copied installation asks for a password | Sign in again. Saved logins are tied to the Windows user or mobile device that protected them. |

Keep your personal `data` folder private. For a copy to share with someone else, use a fresh release folder.

[Back to the project README](../README.md)
