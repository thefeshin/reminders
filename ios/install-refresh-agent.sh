#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REFRESH_SCRIPT="$SCRIPT_DIR/refresh-iphone.sh"
LOCAL_ENV="$SCRIPT_DIR/local.env"
LOCAL_ENV_EXAMPLE="$SCRIPT_DIR/local.env.example"

if [ -f "$LOCAL_ENV" ]; then
  # shellcheck disable=SC1090
  . "$LOCAL_ENV"
fi

UDID=${DEVICE_UDID:-}
TEAM=${APPLE_TEAM_ID:-}
LABEL="${AGENT_LABEL:-me.thefeshin.reminders-iphone-refresh}"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/reminders-iphone-refresh.log"
UID_NUM=$(id -u)
DOMAIN="gui/$UID_NUM"
SERVICE="$DOMAIN/$LABEL"

usage() {
  cat <<'EOF'
Usage: install-refresh-agent.sh <install|uninstall|status>

Commands:
  install    Write the LaunchAgent plist and load it with launchctl
  uninstall  Unload the LaunchAgent and remove the plist
  status     Show LaunchAgent status and run refresh-iphone.sh --status
EOF
}

xml_escape() {
  printf '%s' "$1" | sed \
    -e 's/&/\&amp;/g' \
    -e 's/</\&lt;/g' \
    -e 's/>/\&gt;/g'
}

cmd_install() {
  missing_vars=""
  if [ -z "$UDID" ]; then
    missing_vars="DEVICE_UDID"
  fi
  if [ -z "$TEAM" ]; then
    missing_vars="${missing_vars:+$missing_vars, }APPLE_TEAM_ID"
  fi
  if [ -n "$missing_vars" ]; then
    printf 'Error: missing required configuration (%s). Copy %s to %s and fill in your values.\n' \
      "$missing_vars" "$LOCAL_ENV_EXAMPLE" "$LOCAL_ENV" >&2
    exit 1
  fi

  if [ ! -f "$REFRESH_SCRIPT" ]; then
    printf 'Error: refresh script not found at %s\n' "$REFRESH_SCRIPT" >&2
    exit 1
  fi

  mkdir -p "$(dirname -- "$PLIST")" "$(dirname -- "$LOG")"

  esc_label=$(xml_escape "$LABEL")
  esc_script=$(xml_escape "$REFRESH_SCRIPT")
  esc_log=$(xml_escape "$LOG")

  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$esc_label</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/sh</string>
		<string>$esc_script</string>
	</array>
	<key>StartInterval</key>
	<integer>600</integer>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardOutPath</key>
	<string>$esc_log</string>
	<key>StandardErrorPath</key>
	<string>$esc_log</string>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PATH</key>
		<string>/usr/bin:/bin:/usr/sbin:/sbin</string>
	</dict>
</dict>
</plist>
EOF

  launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
  launchctl bootstrap "$DOMAIN" "$PLIST"
  printf 'Installed and loaded LaunchAgent: %s\n' "$PLIST"
}

cmd_uninstall() {
  launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
  rm -f -- "$PLIST"
  printf 'Unloaded and removed LaunchAgent: %s\n' "$PLIST"
}

cmd_status() {
  printf 'LaunchAgent (%s):\n' "$LABEL"
  if print_out=$(launchctl print "$SERVICE" 2>/dev/null); then
    printf '  loaded: yes\n'
    printf '%s\n' "$print_out" | awk '
      /^\t(state|last exit code) = / {
        sub(/^\t/, "  ")
        print
      }
    '
  else
    printf '  loaded: no\n'
  fi

  if [ -f "$PLIST" ]; then
    printf '  plist: %s (present)\n' "$PLIST"
  else
    printf '  plist: %s (missing)\n' "$PLIST"
  fi

  printf '\n'
  /bin/sh "$REFRESH_SCRIPT" --status
}

if [ "$#" -eq 0 ]; then
  usage
  exit 0
fi

case "$1" in
  install)
    cmd_install
    ;;
  uninstall)
    cmd_uninstall
    ;;
  status)
    cmd_status
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    printf 'Unknown command: %s\n' "$1" >&2
    usage >&2
    exit 2
    ;;
esac
