# Reminders (iOS)

Native SwiftUI iOS companion app for viewing, editing, and getting notifications and alarms for your plain-text Reminders folder on iPhone.

## Building and Running in Xcode

Open `ios/WorkReminders.xcodeproj` in Xcode.

- **iOS Simulator:** pick any iPhone simulator destination and press **Run** (`⌘R`). No Apple Developer team is required for simulator builds.
- **Physical iPhone:**
  1. Select the `WorkReminders` target and open **Signing & Capabilities**.
  2. Pick **your own Team** (`project.pbxproj` contains the author's `DEVELOPMENT_TEAM`, which will not sign for your account).
  3. Change the **Bundle Identifier** to one unique to your account if Xcode reports a signing conflict.
  4. Select your iPhone and press **Run** (`⌘R`).

### Command-line Build & Install

```sh
xcodebuild \
  -project WorkReminders.xcodeproj \
  -scheme WorkReminders \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ~/Library/Caches/reminders-iphone/build \
  -allowProvisioningUpdates \
  build

xcrun devicectl device install app \
  --device <YOUR_DEVICE_UDID> \
  ~/Library/Caches/reminders-iphone/build/Build/Products/Release-iphoneos/WorkReminders.app
```

Installing over an existing build preserves your app data.

## Optional: Automatic Weekly Re-signing (Free Apple Team)

Apps signed with a free Apple Personal Team expire every 7 days. This directory includes optional helper scripts and a macOS LaunchAgent to renew and reinstall the app over Wi-Fi (or USB) automatically before its provisioning profile expires.

### Configuration (`ios/local.env`)

Copy `local.env.example` to `local.env` (git-ignored) and set your values:

```sh
cp local.env.example local.env
```

| Variable | Required | Description |
|---|---|---|
| `DEVICE_UDID` | Yes | Your iPhone's identifier from `xcrun devicectl list devices` |
| `APPLE_TEAM_ID` | Yes | Your 10-character Apple Team ID from Xcode |
| `BUNDLE_ID` | No | App bundle identifier matching `PRODUCT_BUNDLE_IDENTIFIER` in Xcode |
| `AGENT_LABEL` | No | Label for the user LaunchAgent plist |
| `SIGNING_PROXY_HOST` | No | Host for an optional HTTP proxy for Apple's signing service, if your network needs one |
| `SIGNING_PROXY_PORT` | No | Port for the optional signing proxy; leave empty to skip all proxy checks and never touch macOS proxy settings |

### How It Works

A user LaunchAgent runs `refresh-iphone.sh` at login and every 10 minutes (`StartInterval = 600`). When the app is not due for renewal, the script reads the expiry state file and exits immediately without touching the network or `devicectl`.

- Checks the recorded expiry in `~/Library/Application Support/reminders-iphone/expiry` (falling back to cached `.mobileprovision` files for your team and bundle ID). If more than 48 hours remain, it exits immediately.
- Once within 48 hours of expiry, it builds **first** (building does not need the phone):
  - If a previously built `.app` is already ready (`embedded.mobileprovision` matches `pending-expiry`, has at least 6 hours left, and expires more than 1 hour later than `expiry`), it reuses that pending build and skips rebuilding.
  - Otherwise it moves matching cached provisioning profiles into `old-profiles/` (keeping the 5 newest), runs `xcodebuild -allowProvisioningUpdates`, and saves the built profile's expiry to `pending-expiry`.
  - If `SIGNING_PROXY_PORT` is configured, it verifies the proxy is listening and matches the active network service's saved macOS Web / Secure Web Proxy settings, temporarily enables both proxies only for the `xcodebuild` step, and immediately restores their original states (guarded by `EXIT`/`INT`/`TERM` traps). If `SIGNING_PROXY_PORT` is empty, all proxy checks and `networksetup` calls are skipped.
- Polls `devicectl list devices` every 5 seconds for up to 90 seconds to catch the unlocked iPhone on Wi-Fi (or USB). If the phone is unreachable, it keeps the pending build for the next 10-minute run, sends a throttled macOS warning notification (at most once every 6 hours) when within 24 hours of expiry, and exits cleanly.
- Installs the `.app` via `devicectl`; if installation fails (for example, if the phone locks mid-install), it waits up to 90 seconds and retries once.
- On success, it updates `expiry`, deletes `pending-expiry`, and posts a macOS notification.
- To renew right away instead of waiting for the next LaunchAgent run, use `wait-and-refresh.sh`, which waits for the unlocked phone and triggers the job immediately.

### Requirements

- Mac is awake and logged in (for the LaunchAgent to run).
- iPhone and Mac are on the same Wi-Fi network (or connected by USB), and the iPhone is unlocked briefly during a check window (iOS only reports `connected` over Wi-Fi while unlocked).
- iPhone VPN is off if it blocks local network device discovery.
- If you configured `SIGNING_PROXY_PORT`: your local HTTP proxy is running and saved in macOS system Web / Secure Web Proxy settings for the active network service.

### Commands

```sh
# Install, inspect, or remove the LaunchAgent
sh install-refresh-agent.sh install
sh install-refresh-agent.sh status
sh install-refresh-agent.sh uninstall

# Inspect status or test the refresh script directly
sh refresh-iphone.sh --status
sh refresh-iphone.sh --dry-run
sh refresh-iphone.sh --dry-run --force
sh refresh-iphone.sh --force

# Wait until the iPhone is reachable (unlocked, same Wi-Fi, VPN off), then run
# the job now and print the result (--force renews even if not due)
sh wait-and-refresh.sh
sh wait-and-refresh.sh --force
```

### Log & State Locations

- Log: `~/Library/Logs/reminders-iphone-refresh.log` (automatically trimmed to the last 2,000 lines when over 1 MB)
- State (`expiry`, `pending-expiry`, `last-warn`) & archived profiles (`old-profiles/`): `~/Library/Application Support/reminders-iphone/`
- Build cache: `~/Library/Caches/reminders-iphone/build/`
- LaunchAgent plist: `~/Library/LaunchAgents/<AGENT_LABEL>.plist`
