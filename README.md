# Reminders

Reminders: a small, private, file-based reminders app for iPhone, Mac menu bar, and soon Android and Windows. Your data is two plain text files in a folder you choose — iCloud Drive, OneDrive or Google Drive — no account, no server.

## Features

- Markdown notes (headings, lists, task items, quotes, tables, fenced code blocks, and one-click copyable commands)
- One level of subtasks
- Repeat rules (daily, weekdays, weekly, monthly, yearly, and custom intervals)
- Completed list (optional history with restore)
- Swipe actions on iPhone
- Alert options (custom alert sounds, alarm / sound-in-Focus options)
- Light and dark Indigo Focus theme

## Platforms

| Platform | Status | Notes |
|---|---|---|
| iPhone | Works | Built from source in Xcode with a free Apple team |
| Mac menu bar | Works | Built and installed locally with `sh install.sh` (macOS 14.4+) |
| Android | Planned | Native Kotlin + Jetpack Compose |
| Windows | Planned | Native tray app |

## How syncing works

Each app reads and writes two plain UTF-8 tab-separated files (`reminders.tsv` and `completed.tsv`) inside a folder you pick — for example, a folder in iCloud Drive, OneDrive, or Google Drive. Your cloud drive client syncs the files across devices; there is no sync server or third-party account required.

The on-disk format and cross-platform behavior are specified in [docs/FORMAT.md](docs/FORMAT.md) and verified against golden fixtures in `spec/fixtures/`.

## Building

### Mac

Requires macOS 14.4+ and Apple's Command Line Tools (`xcode-select --install`).

```sh
sh install.sh
```

This compiles our menu bar app as `Reminders.app` into `~/Applications`, registers it to open at login, and launches it in the menu bar. Run `sh install.sh --uninstall` to remove it.

### iPhone

Open `ios/Reminders.xcodeproj` in Xcode, select your own signing team, and build to your iPhone or the simulator. See [ios/README.md](ios/README.md) for setup details and optional automatic 7-day renewal scripts for free Apple Personal Teams.

## Privacy

No server, no account, no analytics, and no tracking. Your reminders stay in plain text files inside the folder you choose.

## Status

Early — expect changes.

License: [MIT](LICENSE).
