#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"

usage() {
    printf 'Usage: %s <version> [--dry-run]\n' "$(basename -- "$0")" >&2
    printf 'Example: %s 0.1.0 --dry-run\n' "$(basename -- "$0")" >&2
    exit 1
}

die() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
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

VERSION=""
DRY_RUN=0

for arg in "$@"; do
    case "$arg" in
        --dry-run)
            DRY_RUN=1
            ;;
        -h|--help)
            usage
            ;;
        -*)
            die "Unknown option: $arg"
            ;;
        *)
            if [ -n "$VERSION" ]; then
                die "Unexpected extra argument: $arg"
            fi
            VERSION="$arg"
            ;;
    esac
done

[ -n "$VERSION" ] || usage

case "$VERSION" in
    v*)
        die "Pass the bare version without a leading 'v' (e.g. '0.1.0', not '$VERSION')."
        ;;
esac

if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$'; then
    die "Invalid version format: '$VERSION' (expected semver like 0.1.0)."
fi

TAG="v$VERSION"
TITLE="Reminders $VERSION"

GIT_STATUS="$(git -C "$REPO_ROOT" status --porcelain)"
if [ -n "$GIT_STATUS" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] Warning: git working tree is not clean (a non-dry-run release will abort here).\n' >&2
    else
        die "Git working tree is not clean. Commit or stash all changes before drafting a release."
    fi
fi

APK_NAME="Reminders-${VERSION}.apk"
APK_PATH="$DIST_DIR/$APK_NAME"
APK_SHA_PATH="$DIST_DIR/${APK_NAME}.sha256"

[ -f "$APK_PATH" ] || die "Missing release APK: $APK_PATH (run scripts/build-android-release.sh first)."
[ -f "$APK_SHA_PATH" ] || die "Missing checksum file: $APK_SHA_PATH (run scripts/build-android-release.sh first)."

APK_SHA256="$(compute_file_sha256 "$APK_PATH")"
APK_SHA256_RECORDED="$(awk '{print $1; exit}' "$APK_SHA_PATH")"
if [ "$APK_SHA256" != "$APK_SHA256_RECORDED" ]; then
    die "Checksum mismatch for $APK_PATH (file=$APK_SHA256, recorded=$APK_SHA256_RECORDED)."
fi

WIN_NAME="Reminders-Setup-${VERSION}.exe"
WIN_PATH="$DIST_DIR/$WIN_NAME"
WIN_SHA_PATH="$DIST_DIR/${WIN_NAME}.sha256"
HAS_WIN=0
WIN_SHA256=""

if [ -f "$WIN_PATH" ]; then
    HAS_WIN=1
    WIN_SHA256="$(compute_file_sha256 "$WIN_PATH")"
    if [ -f "$WIN_SHA_PATH" ]; then
        WIN_SHA256_RECORDED="$(awk '{print $1; exit}' "$WIN_SHA_PATH")"
        if [ "$WIN_SHA256" != "$WIN_SHA256_RECORDED" ]; then
            die "Checksum mismatch for $WIN_PATH (file=$WIN_SHA256, recorded=$WIN_SHA256_RECORDED)."
        fi
    fi
fi

NOTES_FILE="$(mktemp "${TMPDIR:-/tmp}/reminders-release-notes.XXXXXX")"
cleanup() {
    rm -f "$NOTES_FILE"
}
trap cleanup EXIT INT TERM

{
    printf '## %s\n\n' "$TITLE"

    printf '### What'\''s included\n\n'
    printf -- '- **Android:** `%s` (signed release APK, Android 9 / API 28 or later)\n' "$APK_NAME"
    if [ "$HAS_WIN" -eq 1 ]; then
        printf -- '- **Windows:** `%s` (per-user installer)\n' "$WIN_NAME"
    fi
    printf '\n'

    printf '### Installing on Android\n\n'
    printf '1. Download `%s` on your Android device.\n' "$APK_NAME"
    printf '2. Tap the downloaded APK and allow **Install unknown apps** for your browser or file manager when prompted.\n'
    printf '3. **Android 2027 developer verification note:** Starting in 2027, certified Android devices may require turning on Android'\''s one-time **"advanced flow"** (which includes a 24-hour wait) to install sideloaded apps from unverified developers.\n'
    printf '4. Alternatively, you can install from a computer using `adb install %s` (which also works without the developer-verification flow).\n\n' "$APK_NAME"

    if [ "$HAS_WIN" -eq 1 ]; then
        printf '### Installing on Windows\n\n'
        printf '1. Download and run `%s`.\n' "$WIN_NAME"
        printf '2. If Windows SmartScreen warns about an unrecognized app, select **More info** -> **Run anyway**.\n\n'
    fi

    printf '### SHA-256 checksums\n\n'
    printf '```text\n'
    printf '%s  %s\n' "$APK_SHA256" "$APK_NAME"
    if [ "$HAS_WIN" -eq 1 ]; then
        printf '%s  %s\n' "$WIN_SHA256" "$WIN_NAME"
    fi
    printf '```\n\n'
    printf 'Verify locally with `shasum -a 256 -c %s.sha256` (macOS/Linux).\n' "$APK_NAME"
} > "$NOTES_FILE"

set -- "$APK_PATH" "$APK_SHA_PATH"
if [ "$HAS_WIN" -eq 1 ]; then
    set -- "$@" "$WIN_PATH"
    if [ -f "$WIN_SHA_PATH" ]; then
        set -- "$@" "$WIN_SHA_PATH"
    fi
fi

TAG_EXISTS=0
if git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1; then
    TAG_EXISTS=1
fi

if [ "$DRY_RUN" -eq 1 ]; then
    printf '=== DRY RUN ===\n'
    if [ "$TAG_EXISTS" -eq 1 ]; then
        printf 'Tag: %s already exists locally (would reuse it).\n' "$TAG"
    else
        printf 'Tag command:\n  git tag -a %s -m "%s"\n' "$TAG" "$TITLE"
    fi
    printf '\nGitHub release command:\n  gh release create %s --draft --title "%s" --notes-file <generated-notes>' "$TAG" "$TITLE"
    for asset in "$@"; do
        rel_asset="${asset#"$REPO_ROOT/"}"
        printf ' %s' "$rel_asset"
    done
    printf '\n\n=== GENERATED RELEASE NOTES ===\n'
    cat "$NOTES_FILE"
    exit 0
fi

command -v gh >/dev/null 2>&1 || die "'gh' CLI is required to draft a GitHub Release."

if [ "$TAG_EXISTS" -eq 0 ]; then
    printf 'Creating annotated local tag %s...\n' "$TAG"
    git -C "$REPO_ROOT" tag -a "$TAG" -m "$TITLE"
else
    printf 'Using existing local tag %s...\n' "$TAG"
fi

printf 'Drafting GitHub Release %s...\n' "$TAG"
(
    cd "$REPO_ROOT"
    gh release create "$TAG" \
        --draft \
        --title "$TITLE" \
        --notes-file "$NOTES_FILE" \
        "$@"
)
