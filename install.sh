#!/bin/sh
# Builds "Work Reminders", a menu bar app for work follow-ups, installs it in
# ~/Applications, makes it open at login and starts it. Run it again after
# changing WorkReminders.swift.
#
#   sh install.sh               build, install and start
#   sh install.sh --uninstall   quit it, remove the app and its login item
#
# It needs Apple's Command Line Tools (swiftc).
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
APP="$HOME/Applications/Work Reminders.app"
BUNDLE_ID=dev.ai-sub.work-reminders
EXECUTABLE=WorkReminders
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
# Extra swiftc flags, for test builds only.
SWIFT_FLAGS=${SWIFT_FLAGS:-}

info() { printf '%s\n' "$*"; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

quit_running() {
  pkill -TERM -x -u "$(id -u)" "$EXECUTABLE" 2>/dev/null || return 0
  i=0
  while pgrep -x -u "$(id -u)" "$EXECUTABLE" >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
    sleep 0.25
    i=$((i + 1))
  done
}

# build DIR: puts "Work Reminders.app" in DIR.
build() {
  command -v swiftc >/dev/null 2>&1 ||
    die "swiftc not found; install Apple's Command Line Tools with: xcode-select --install"
  app="$1/Work Reminders.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  # shellcheck disable=SC2086 # SWIFT_FLAGS is meant to split
  swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.4" \
    $SWIFT_FLAGS -o "$app/Contents/MacOS/$EXECUTABLE" \
    "$HERE/WorkReminders.swift" "$HERE"/ios/WorkReminders/Shared/*.swift "$HERE"/ios/WorkReminders/SharedUI/*.swift
  cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Work Reminders</string>
  <key>CFBundleDisplayName</key><string>Work Reminders</string>
  <key>CFBundleExecutable</key><string>$EXECUTABLE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
  codesign --force --sign - "$app" 2>/dev/null
}

write_login_agent() {
  mkdir -p "$(dirname "$AGENT")"
  cat >"$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/$EXECUTABLE</string></array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
EOF
}

case "${1:-}" in
--uninstall)
  quit_running
  rm -rf "$APP"
  rm -f "$AGENT"
  info "Work Reminders removed."
  exit 0
  ;;
--build)
  # Test builds: sh install.sh --build DIR
  [ -n "${2:-}" ] || die "--build needs a folder"
  mkdir -p "$2"
  build "$2"
  info "built $2/Work Reminders.app"
  exit 0
  ;;
"") ;;
*) die "unknown option: $1 (use --uninstall, or no option to install)" ;;
esac

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
info "Building Work Reminders..."
build "$tmp_dir"
quit_running
first_install=yes
[ -d "$APP" ] && first_install=no
mkdir -p "$HOME/Applications"
rm -rf "$APP"
mv "$tmp_dir/Work Reminders.app" "$APP"
# Open at login on the first install. After that, keep what was chosen in the
# app's menu (Open at Login).
if [ "$first_install" = yes ]; then
  write_login_agent
fi
open "$APP"
info "Work Reminders is installed in $APP and running: look for the bell icon in the menu bar."
