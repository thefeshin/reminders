#!/bin/sh
# Builds our "Reminders" menu bar app, installs it in ~/Applications, makes it
# open at login and starts it. Run it again after changing Reminders.swift.
#
#   sh install.sh               build, install and start
#   sh install.sh --uninstall   quit it, remove the app and its login item
#
# It needs Apple's Command Line Tools (swiftc).
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
APP="$HOME/Applications/Reminders.app"
BUNDLE_ID=dev.ai-sub.reminders
EXECUTABLE=Reminders
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
CONFIG_DIR="$HOME/.config/reminders"
# Extra swiftc flags, for test builds only.
SWIFT_FLAGS=${SWIFT_FLAGS:-}

info() { printf '%s\n' "$*"; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

regex_escape() {
  printf '%s\n' "$1" | sed 's/[][\.^$*+?(){}|]/\\&/g'
}

# Match only an executable inside ~/Applications by anchored full path so we
# never match Apple's /System/Applications/Reminders.app.
quit_app() {
  exec_path="$1"
  pattern="^$(regex_escape "$exec_path")([[:space:]]|\$)"
  pkill -TERM -f -u "$(id -u)" "$pattern" 2>/dev/null || return 0
  i=0
  while pgrep -f -u "$(id -u)" "$pattern" >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
    sleep 0.25
    i=$((i + 1))
  done
}

quit_running() {
  quit_app "$APP/Contents/MacOS/$EXECUTABLE"
}

# build DIR: puts "Reminders.app" in DIR.
build() {
  command -v swiftc >/dev/null 2>&1 ||
    die "swiftc not found; install Apple's Command Line Tools with: xcode-select --install"
  app="$1/Reminders.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  # shellcheck disable=SC2086 # SWIFT_FLAGS is meant to split
  swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.4" \
    $SWIFT_FLAGS -o "$app/Contents/MacOS/$EXECUTABLE" \
    "$HERE/Reminders.swift" "$HERE"/ios/Reminders/Shared/*.swift "$HERE"/ios/Reminders/SharedUI/*.swift
  cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Reminders</string>
  <key>CFBundleDisplayName</key><string>Reminders</string>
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

# One-time migration for installs made under the previous app name.
# Runs only during normal install, after the new app has been built and moved into place.
migrate_old_name() {
  migrate_tmp="$1"
  old_app="$HOME/Applications/Work Reminders.app"
  old_bundle_id=dev.ai-sub.work-reminders
  old_executable=WorkReminders
  old_agent="$HOME/Library/LaunchAgents/$old_bundle_id.plist"
  old_config_dir="$HOME/.config/work-reminders"

  migrated_from_old=no
  had_old_agent=no
  if [ -d "$old_app" ]; then
    migrated_from_old=yes
  fi
  if [ -e "$old_agent" ] || [ -L "$old_agent" ]; then
    had_old_agent=yes
  fi

  quit_app "$old_app/Contents/MacOS/$old_executable"

  # Copy preferences if the new domain does not exist yet (leave the old domain intact).
  if ! defaults read "$BUNDLE_ID" >/dev/null 2>&1 &&
     defaults read "$old_bundle_id" >/dev/null 2>&1; then
    prefs_plist="$migrate_tmp/legacy-prefs.plist"
    if defaults export "$old_bundle_id" "$prefs_plist" >/dev/null 2>&1; then
      defaults import "$BUNDLE_ID" "$prefs_plist" >/dev/null 2>&1 || true
    fi
  fi

  # Move the old default config folder or symlink itself (never its target).
  old_cfg_exists=no
  new_cfg_exists=no
  if [ -L "$old_config_dir" ] || [ -e "$old_config_dir" ]; then
    old_cfg_exists=yes
  fi
  if [ -L "$CONFIG_DIR" ] || [ -e "$CONFIG_DIR" ]; then
    new_cfg_exists=yes
  fi
  if [ "$old_cfg_exists" = yes ] && [ "$new_cfg_exists" = no ]; then
    mkdir -p "$(dirname "$CONFIG_DIR")"
    mv "$old_config_dir" "$CONFIG_DIR"
  elif [ "$old_cfg_exists" = yes ] && [ "$new_cfg_exists" = yes ]; then
    info "Note: both $old_config_dir and $CONFIG_DIR exist; leaving both untouched."
  fi

  # Preserve the previous Open at Login choice when upgrading from the old app.
  if [ "$migrated_from_old" = yes ]; then
    if [ "$had_old_agent" = yes ]; then
      write_login_agent
    else
      rm -f "$AGENT"
    fi
  fi
  rm -f "$old_agent"

  # Remove the old app bundle now that the new app is in place.
  rm -rf "$old_app"
}

case "${1:-}" in
--uninstall)
  quit_running
  rm -rf "$APP"
  rm -f "$AGENT"
  info "Reminders menu bar app removed."
  exit 0
  ;;
--build)
  # Test builds: sh install.sh --build DIR
  [ -n "${2:-}" ] || die "--build needs a folder"
  mkdir -p "$2"
  build "$2"
  info "built $2/Reminders.app"
  exit 0
  ;;
"") ;;
*) die "unknown option: $1 (use --uninstall, or no option to install)" ;;
esac

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
info "Building Reminders menu bar app..."
build "$tmp_dir"
quit_running
had_new_app=no
if [ -d "$APP" ]; then
  had_new_app=yes
fi
mkdir -p "$HOME/Applications"
rm -rf "$APP"
mv "$tmp_dir/Reminders.app" "$APP"
migrate_old_name "$tmp_dir"
# Open at login on a fresh install. When upgrading from the old app,
# migrate_old_name keeps the previous Open at Login choice; subsequent installs
# keep what was chosen in the app's menu.
if [ "$migrated_from_old" = no ] && [ "$had_new_app" = no ]; then
  write_login_agent
fi
open "$APP"
info "Reminders (menu bar app) is installed in $APP and running: look for the bell icon in the menu bar."
