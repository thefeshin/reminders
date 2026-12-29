#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
ANDROID_DIR="$REPO_ROOT/android"
VERSION_FILE="$ANDROID_DIR/version.properties"
DIST_DIR="$REPO_ROOT/dist"

DEFAULT_KEYSTORE_FILE="$HOME/Library/Application Support/reminders-android-signing/release.jks"
DEFAULT_KEY_ALIAS="reminders"
DEFAULT_EXPECTED_CERT_SHA256="A0:A7:84:C3:36:33:63:97:4D:6D:9F:E3:A4:90:25:AE:7A:C6:44:CB:13:D6:FE:F0:12:76:D2:D5:1B:95:24:C3"

KEYSTORE_FILE="${WR_KEYSTORE_FILE:-$DEFAULT_KEYSTORE_FILE}"
KEY_ALIAS="${WR_KEY_ALIAS:-$DEFAULT_KEY_ALIAS}"
EXPECTED_CERT_SHA256="${WR_EXPECTED_CERT_SHA256:-$DEFAULT_EXPECTED_CERT_SHA256}"

die() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
}

read_prop() {
    prop_key="$1"
    prop_file="$2"
    awk -F '=' -v key="$prop_key" '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        {
            k = $1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
            if (k == key) {
                v = substr($0, index($0, "=") + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                print v
                exit
            }
        }
    ' "$prop_file"
}

normalize_sha256() {
    printf '%s' "$1" | tr -d ':\t\r\n ' | tr '[:lower:]' '[:upper:]'
}

format_sha256() {
    normalize_sha256 "$1" | sed 's/../&:/g; s/:$//'
}

find_apksigner() {
    if command -v apksigner >/dev/null 2>&1; then
        command -v apksigner
        return 0
    fi

    local_sdk=""
    if [ -f "$ANDROID_DIR/local.properties" ]; then
        local_sdk="$(read_prop "sdk.dir" "$ANDROID_DIR/local.properties" | sed 's/\\:/:/g; s/\\\\/\\/g')"
    fi

    for sdk_root in \
        "${ANDROID_HOME:-}" \
        "${ANDROID_SDK_ROOT:-}" \
        "$local_sdk" \
        "/opt/homebrew/share/android-commandlinetools" \
        "$HOME/Library/Android/sdk"
    do
        [ -n "$sdk_root" ] || continue
        [ -d "$sdk_root/build-tools" ] || continue
        best=""
        for candidate in "$sdk_root"/build-tools/*/apksigner; do
            if [ -x "$candidate" ]; then
                best="$candidate"
            fi
        done
        if [ -n "$best" ]; then
            printf '%s\n' "$best"
            return 0
        fi
    done

    return 1
}

compute_file_sha256() {
    target_file="$1"
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$target_file" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$target_file" | awk '{print $1}'
    else
        die "Neither shasum nor sha256sum is available."
    fi
}

[ -f "$VERSION_FILE" ] || die "Missing version file: $VERSION_FILE"
VERSION_NAME="$(read_prop "versionName" "$VERSION_FILE")"
VERSION_CODE="$(read_prop "versionCode" "$VERSION_FILE")"
[ -n "$VERSION_NAME" ] || die "versionName is missing in $VERSION_FILE"
[ -n "$VERSION_CODE" ] || die "versionCode is missing in $VERSION_FILE"

[ -f "$KEYSTORE_FILE" ] || die "Keystore file not found: $KEYSTORE_FILE (set WR_KEYSTORE_FILE to override)"
[ -n "$KEY_ALIAS" ] || die "WR_KEY_ALIAS must not be empty."

if [ "${WR_KEYSTORE_PASSWORD+set}" = "set" ]; then
    KEYSTORE_PASSWORD="$WR_KEYSTORE_PASSWORD"
    [ -n "$KEYSTORE_PASSWORD" ] || die "WR_KEYSTORE_PASSWORD is set but empty."
else
    command -v security >/dev/null 2>&1 || die "WR_KEYSTORE_PASSWORD is unset and macOS 'security' CLI is unavailable."
    KEYSTORE_PASSWORD="$(security find-generic-password -a reminders-android -s reminders-android-release-keystore -w)" \
        || die "Could not read keystore password from macOS Keychain (account=reminders-android, service=reminders-android-release-keystore)."
    [ -n "$KEYSTORE_PASSWORD" ] || die "Keystore password retrieved from macOS Keychain is empty."
fi

if [ -z "${JAVA_HOME:-}" ] && [ -d "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" ]; then
    JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
    export JAVA_HOME
fi
if [ -n "${JAVA_HOME:-}" ]; then
    PATH="$JAVA_HOME/bin:$PATH"
    export PATH
fi

APKSIGNER="$(find_apksigner)" || die "Could not locate apksigner in PATH or Android SDK build-tools."

printf 'Building Reminders Android release %s (%s)...\n' "$VERSION_NAME" "$VERSION_CODE"

export WR_KEYSTORE_FILE="$KEYSTORE_FILE"
export WR_KEYSTORE_PASSWORD="$KEYSTORE_PASSWORD"
export WR_KEY_ALIAS="$KEY_ALIAS"
if [ "${WR_KEY_PASSWORD+set}" = "set" ]; then
    export WR_KEY_PASSWORD
fi

(
    cd "$ANDROID_DIR"
    ./gradlew :core:test :app:testDebugUnitTest :app:lintRelease :app:assembleRelease --console=plain
)

RELEASE_APK="$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk"
[ -f "$RELEASE_APK" ] || die "Expected release APK was not produced: $RELEASE_APK"

VERIFY_OUTPUT="$("$APKSIGNER" verify --print-certs "$RELEASE_APK" 2>&1)" \
    || die "APK signature verification failed: $VERIFY_OUTPUT"

CERT_DIGESTS="$(
    printf '%s\n' "$VERIFY_OUTPUT" | awk '
        /certificate SHA-256 digest:/ {
            print $NF
        }
    '
)"
[ -n "$CERT_DIGESTS" ] || die "Could not parse certificate SHA-256 digest from apksigner output."

EXPECTED_NORM="$(normalize_sha256 "$EXPECTED_CERT_SHA256")"
EXPECTED_FMT="$(format_sha256 "$EXPECTED_NORM")"
ACTUAL_FMT=""

for digest in $CERT_DIGESTS; do
    ACTUAL_NORM="$(normalize_sha256 "$digest")"
    ACTUAL_FMT="$(format_sha256 "$ACTUAL_NORM")"
    if [ "$ACTUAL_NORM" != "$EXPECTED_NORM" ]; then
        printf 'Error: APK signing certificate SHA-256 mismatch.\n' >&2
        printf '  Expected: %s\n' "$EXPECTED_FMT" >&2
        printf '  Actual:   %s\n' "$ACTUAL_FMT" >&2
        exit 1
    fi
done

mkdir -p "$DIST_DIR"
OUT_NAME="Reminders-${VERSION_NAME}.apk"
OUT_APK="$DIST_DIR/$OUT_NAME"
OUT_SHA256="$DIST_DIR/${OUT_NAME}.sha256"

cp -f "$RELEASE_APK" "$OUT_APK"
APK_SHA256="$(compute_file_sha256 "$OUT_APK")"
printf '%s  %s\n' "$APK_SHA256" "$OUT_NAME" > "$OUT_SHA256"

APK_BYTES="$(wc -c < "$OUT_APK" | tr -d ' ')"
APK_MB="$(awk -v bytes="$APK_BYTES" 'BEGIN { printf "%.2f", bytes / 1048576 }')"

printf '\nRelease APK verified and packaged:\n'
printf '  Version:     %s (versionCode %s)\n' "$VERSION_NAME" "$VERSION_CODE"
printf '  Output:      %s\n' "$OUT_APK"
printf '  Checksum:    %s\n' "$OUT_SHA256"
printf '  Size:        %s bytes (%s MB)\n' "$APK_BYTES" "$APK_MB"
printf '  APK SHA-256: %s\n' "$APK_SHA256"
printf '  Cert SHA-256: %s\n' "$ACTUAL_FMT"
