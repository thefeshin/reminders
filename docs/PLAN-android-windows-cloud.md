# Plan: Android (APK), Windows (installer), Google Drive + OneDrive, GitHub releases

Status: decided 2026-12-28. Phase 0 is starting. Things only the owner can do are marked **YOU**.

## 1. Decisions

| # | Decision |
|---|---|
| 1 | **Android:** native Kotlin + Jetpack Compose. **Windows:** [Blood](https://github.com/anomalyco/blood) with its `ui` library. |
| 2 | **Storage:** each person picks a folder. It can be inside iCloud Drive, OneDrive or Google Drive. There's no server and no task-service sync. |
| 3 | **Cloud services:** Google Drive and OneDrive, plus iCloud Drive where the platform allows it. |
| 4 | **Releases:** GitHub Releases, published with the `gh` CLI: the APK and a Windows installer. |
| 5 | **Users:** other people, not just the owner. |

## 2. Facts that shape the design

### 2.1 Which folder works where

| | iCloud Drive | OneDrive | Google Drive |
|---|---|---|---|
| **iPhone** | Files picker (works today) | Files picker through the OneDrive app's file provider (**test**) | Files picker through the Google Drive app's file provider (**test**) |
| **Mac** | `~/Library/Mobile Documents/…` (works today) | `~/Library/CloudStorage/OneDrive-…` | `~/Library/CloudStorage/GoogleDrive-…/My Drive` |
| **Windows** | the *iCloud for Windows* folder | the OneDrive folder | Google Drive for desktop (`G:\My Drive`) |
| **Android** | **impossible** (no API, no client) | Microsoft Graph API, with a folder browser inside the app | Google Drive API (see 4.3) |

- The desktop apps only see a plain folder, which the provider's own client keeps in sync.
- **Android can't use the system folder picker for cloud folders.** Android's folder picker (`ACTION_OPEN_DOCUMENT_TREE`) only fully works for folders on the device: the Google Drive and OneDrive apps don't offer whole folders there. So the Android app talks to each provider's API itself.
- **Android has no iCloud path.** A person who wants their Android phone in sync keeps the folder in OneDrive or Google Drive. The owner's own data is in iCloud today, so it would have to move before the owner's Android phone could join.

### 2.2 Blood on Windows (checked 2026-12-28, Blood v0.0.25)

What's available:
- Blood describes itself as "early pre-alpha… no backward compatibility before 1.0".
- The Windows x64 target is "experimental", although Blood's CI tests it.
- The `ui` library draws native windows on Windows using Win32, Direct3D 12 and DirectWrite.

Gaps we have to fill ourselves through Win32 FFI:
- **No tray icon or menu API** (issues #169 and #9194). We'll use `Shell_NotifyIconW`, a popup menu, and re-add the icon when Explorer restarts (`TaskbarCreated`).
- **No Windows notifications** (issue #350): `ui.desktop.Host.notify` always returns `Unsupported`.
  - First version: use the notification-area balloon (`Shell_NotifyIconW` + `NIF_INFO`). Windows 10/11 shows it as a toast, and it needs no AppUserModelID.
  - Later: real toasts with buttons. These need an AppUserModelID and a Start-menu shortcut, which the installer can create.
- **Sound:** `PlaySoundW`, which also plays during Do Not Disturb, like the Mac's "sound in Focus" option.
- **Single instance:** a named mutex.
- **Folder picker:** `IFileOpenDialog` with `FOS_PICKFOLDERS`, if `ui.desktop` can't pick folders.
- **Change watching:** `ReadDirectoryChangesW`, or polling every 2 s. OneDrive, Google Drive and iCloud placeholder files download automatically when they're read.

Risks and how we handle them:
- **Breaking compiler changes:** pin the exact compiler version in the repo and in CI, and upgrade on purpose.
- **TLS:** Blood's TLS and crypto code is unaudited, so the Windows app makes no network calls of its own; it only reads a folder. A later update check would use Windows' own WinHTTP through FFI.
- **Building on the Mac:** it isn't documented whether Blood can build Windows apps on a Mac. Windows builds run on GitHub Actions `windows-latest`. Most UI work can still be built and screenshotted on this Mac, because Blood `ui` also runs on macOS arm64.
- **Go/no-go:** a 2–3 day spike (Phase 2a) checks all of this first. The core logic is tested against shared fixtures, so if Blood blocks us, another toolkit can be swapped in without redoing the core.

### 2.3 Shipping to other people

| Item | What it means | Who |
|---|---|---|
| **Google Cloud project + OAuth consent screen** | Uses the `drive.file` scope, which is non-sensitive: brand verification only, no paid security audit. Needs a privacy-policy page and a home page (GitHub Pages works), an Android OAuth client tied to the package name and the signing key's SHA-1, and a web client for the Picker page. | **YOU** (I'll write the step list) |
| **Microsoft Entra app registration** | Free. Covers personal and work accounts as a public client with scopes `Files.ReadWrite offline_access`. Some work tenants need admin consent. Publisher verification removes the "unverified" label. | **YOU** |
| **Android developer verification** | From 2027, certified Android phones only install sideloaded apps from verified developers. Without it, users must turn on the "advanced flow", which includes a one-time 24-hour wait. `adb install` is exempt. Register the package name and signing key in the Android Developer Console; a free limited-distribution tier exists. | **YOU** |
| **Windows SmartScreen** | Unsigned installers show "Windows protected your PC" → More info → Run anyway. Signing is optional later and needs a code-signing certificate. | later |
| **iPhone / Mac for others** | The free Personal Team can't distribute the iPhone app. Others need the paid Apple Developer Program (TestFlight / App Store). The Mac app can ship as an unsigned zip; Gatekeeper will ask the user to confirm the first time. | not planned |
| **Privacy** | No server and no analytics. Data stays in the person's own folder; tokens stay in the platform's secure store. | — |

## 3. Shared format: one spec, four implementations

- The data logic will exist in Swift (iPhone + Mac), Kotlin (Android) and Blood (Windows).
- `docs/FORMAT.md` is the language-neutral spec. It covers:
  - the TSV v2 lines and the notes codec
  - the meta JSON, byte for byte (sorted keys, escaping)
  - the `nextDue` repeat math
  - subtasks, `completed.tsv` and the merge rules
  - the markdown block grammar
- `spec/fixtures/*.json` holds golden cases. Every implementation's tests read the same files, so a change on one side fails the other sides until it's matched.

**Later, before public 1.0:** format v3 adds `created` / `modified` timestamps per reminder, tombstones (`deleted.tsv`), and merging of sync-client conflict copies (`reminders (1).tsv`, `reminders-DESKTOP-X.tsv`). With more devices and three different sync clients writing, whole-file last-writer-wins can lose edits.

## 4. Platform designs

### 4.1 Mac and iPhone changes
- **Mac:** a **Sync folder** setting (Choose… / Reveal in Finder) replaces the hidden `~/.config/work-reminders` symlink. Today's resolved iCloud path stays the default, so nothing changes for the owner.
  - The iCloud download nudges only run when the folder is in iCloud.
  - OneDrive and Google Drive folders (`~/Library/CloudStorage`) rely on coordinated reads, which make the provider download the file.
  - The FSEvents watcher works there unchanged.
- **iPhone:** the folder picker already exists. The iCloud-only freshness code (`startDownloadingUbiquitousItem`) gets a branch for other file providers, and the footer text says which provider is in use. Needs a device test with the OneDrive and Google Drive apps installed.

### 4.2 Android (Kotlin, Compose)
- **Modules:**
  - `core` is pure Kotlin/JVM: TSV, notes, meta JSON, repeat, markdown parser, completed log and merge. It's unit-tested against `spec/fixtures`.
  - `app` is the Compose UI, styled with the Indigo Focus palette (light and dark).
- **Requirements:** minimum Android 9 (API 28), targeting the latest SDK.
- **Features at parity:**
  - list, composer and markdown notes
  - one level of subtasks, repeat rules, and the Completed list
  - swipe actions (`SwipeToDismissBox`) and the same settings
- **Alerts:**
  - Exact alarms through `AlarmManager`. `setAlarmClock` handles "Ring even when Silent".
  - `USE_EXACT_ALARM` is allowed outside Google Play.
  - Notification channels, one per alert profile. Android, unlike the iPhone, can do "sound, no vibration".
  - An alarm-usage audio channel and a full-screen intent for ringing alarms.
  - Alarms are rescheduled after reboot or a time or time-zone change.
- **Sync:**
  - Syncs on open, after each edit, and through WorkManager every 15 min.
  - Every write re-reads the file first and checks its version: an ETag `If-Match` on OneDrive; on Google Drive, the file's version is checked before and after the write. A conflict means re-read, merge, retry.
- **Storage backends** (one `FolderBackend` interface):
  1. **This phone only:** app storage.
  2. **A folder on this phone:** Android's folder picker. This also works for providers that support whole folders, such as Nextcloud.
  3. **OneDrive:** MSAL for Android plus Microsoft Graph, with a folder browser inside the app.
  4. **Google Drive:** the Drive REST API with the `drive.file` scope, which only shows files this app created or that the user picked. Two ways to connect:
     - "Create a Reminders folder", then point the desktops at that folder in Google Drive for desktop.
     - "Use an existing folder" through Google Picker. The Picker only exists on the web, so this needs a small Picker page hosted on GitHub Pages that hands the choice back to the app.
     - Spike this early. The fallback is creating the folder from Android first.
- **Build:**
  - Builds on this Mac with JDK 21 and the Android command-line tools (installed via Homebrew), using the Gradle wrapper.
  - The Android emulator is used for screenshots.
  - The release keystore is created once and backed up; losing it blocks updates. A copy goes into GitHub Actions secrets.

### 4.3 Windows (Blood)
- **Shape:**
  - A tray app that mirrors the Mac menu-bar panel. The tray icon shows how many reminders are due, and clicking it opens a panel anchored to the tray.
  - The panel has the same list, composer, markdown notes, repeat, subtasks, Completed list and settings (theme, sound, keep completed, folder).
- **Alerts:** fired by the running app at due time (balloon toast + `PlaySoundW`). The app starts at login.
- **Core:** a Blood port of the shared format, checked with `blood test` against the same fixtures.
- **Installer:** an Inno Setup per-user EXE.
  - No admin rights; installs to `%LOCALAPPDATA%`.
  - "Start at login" checkbox (HKCU Run key) and an uninstaller.
  - Built on the Windows CI runner.

### 4.4 GitHub releases
- **The project folder isn't a git repository yet.** Steps:
  1. `git init`, plus a `.gitignore` for build outputs and keystores.
  2. Create the repo with `gh repo create` and push.
  3. Release with `gh release create vX.Y.Z <apk> <setup.exe>`.
- A tag-triggered GitHub Actions workflow builds:
  - the signed APK on Ubuntu
  - the Blood app and the Inno Setup installer on `windows-latest`
  - optionally, the unsigned Mac app zip

  It then attaches them to the release.
- **Repo visibility:** releases are only public if the repo is public. The alternative is a private code repo plus a public releases-only repo (`gh release create --repo owner/reminders-releases`).
- **Update check:** Android and Windows look up the latest GitHub release, at most once a day, and offer the download.

## 5. Roadmap

| Phase | What | Effort |
|---|---|---|
| **0a** | `docs/FORMAT.md` + `spec/fixtures/` + Swift fixture tests | 1–2 days |
| **0b** | Mac **Sync folder** setting; iPhone freshness for non-iCloud providers | 1–2 days |
| **0c** | git + GitHub repo (after the visibility choice) | hours |
| **2a** | **Blood spike, go/no-go**, done early because it's the biggest unknown: a `ui` window, tray icon, balloon toast and folder dialog, built on the Windows runner and packaged with Inno Setup | 2–3 days |
| **1** | Android: core + fixtures → UI → alerts → storage: local, device folder, OneDrive, Google Drive → signed APK | 3–4 weeks |
| **2b–e** | Windows: core port → tray panel UI → alerts → installer + CI | 3–5 weeks |
| **3** | Release workflow, update checks, install docs for other people, GitHub Pages (privacy policy, Picker page) | 3–4 days |
| **4** | Format v3 (timestamps, tombstones, conflict-copy merge) in all four apps | ~1 week |

## 6. Open items

1. GitHub repo visibility (public, or private code + public releases repo).
2. A Windows PC for real testing, or a Windows 11 VM on this Mac, or CI only.
3. A real Android phone for testing, or only the emulator.
4. **YOU:** the Google Cloud and Microsoft Entra registrations (step list will come with Phase 1's storage work), Android developer verification before the 2027 enforcement.
