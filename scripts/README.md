# Release Scripts

Local release tooling for building signed Android release APKs and drafting GitHub Releases. The production signing keystore never enters this repository or CI; release APKs are built and signed locally on the owner's Mac.

## `scripts/build-android-release.sh`

Builds, tests, lints, signs, shrinks (R8 + resource shrinking), and verifies the Android release APK, then copies it to `dist/`.

### Inputs (environment variables)

| Variable | Default | Description |
| --- | --- | --- |
| `WR_KEYSTORE_FILE` | `$HOME/Library/Application Support/reminders-android-signing/release.jks` | Path to the release JKS keystore. |
| `WR_KEY_ALIAS` | `reminders` | Key alias inside the keystore. |
| `WR_KEYSTORE_PASSWORD` | macOS Keychain (`security find-generic-password -a reminders-android -s reminders-android-release-keystore -w`) | Keystore password. Never echoed. |
| `WR_KEY_PASSWORD` | Same as `WR_KEYSTORE_PASSWORD` | Optional key password if different from the keystore password. |
| `WR_EXPECTED_CERT_SHA256` | `A0:A7:84:C3:36:33:63:97:4D:6D:9F:E3:A4:90:25:AE:7A:C6:44:CB:13:D6:FE:F0:12:76:D2:D5:1B:95:24:C3` | Expected signing certificate SHA-256 fingerprint. |

Version metadata is read from `android/version.properties` (`versionName` and `versionCode`).

### What it does

1. Runs `:core:test`, `:app:testDebugUnitTest`, `:app:lintRelease`, and `:app:assembleRelease`.
2. Verifies the signed APK with `apksigner verify --print-certs` and asserts that Signer #1's SHA-256 matches `WR_EXPECTED_CERT_SHA256`.
3. Writes `dist/Reminders-<versionName>.apk` and `dist/Reminders-<versionName>.apk.sha256`.
4. Prints the version, APK size, APK SHA-256, and signing certificate SHA-256.

### Usage

```sh
# Production release (reads keystore from default path and password from macOS Keychain)
sh scripts/build-android-release.sh

# Test release with a throwaway keystore
WR_KEYSTORE_FILE=/tmp/wr-test-signing/test.jks \
WR_KEYSTORE_PASSWORD=testpass \
WR_KEY_ALIAS=testkey \
WR_EXPECTED_CERT_SHA256=AA:BB:... \
sh scripts/build-android-release.sh
```

---

## `scripts/draft-github-release.sh`

Creates an annotated git tag `v<version>` (if it does not already exist) and creates a **draft** GitHub Release via `gh release create`, attaching all matching artifacts and `.sha256` checksum files from `dist/`.

### Requirements

- Clean git working tree (enforced on real runs; `--dry-run` warns and continues).
- `dist/Reminders-<version>.apk` and `dist/Reminders-<version>.apk.sha256` present (verified against each other).
- Optional: `dist/Reminders-Setup-<version>.exe` (and `dist/Reminders-Setup-<version>.exe.sha256`) will also be attached automatically when present.
- Authenticated `gh` CLI (not required for `--dry-run`).

### Usage

```sh
# Preview the exact git tag / gh command and generated release notes
sh scripts/draft-github-release.sh 0.1.0 --dry-run

# Create the annotated tag locally and upload a draft GitHub Release
sh scripts/draft-github-release.sh 0.1.0
```

`draft-github-release.sh` never runs `git push`; `gh release create` pushes the tag when creating the draft release. Review and publish the draft on GitHub when ready.
