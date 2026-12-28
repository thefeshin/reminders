#!/bin/sh
# Waits until the iPhone is reachable (USB or same Wi-Fi), then runs the
# refresh job and prints what happened. Use it when you want a renewal now
# instead of waiting for the LaunchAgent's next 2-hour check.
#
#   sh wait-and-refresh.sh            run the LaunchAgent job (renews only if due)
#   sh wait-and-refresh.sh --force    renew now even if not due
#
# Unlock the phone, keep it on the Mac's Wi-Fi with its VPN off (or plug it in).
set -eu

HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
LOCAL_ENV="$HERE/local.env"
LOCAL_ENV_EXAMPLE="$HERE/local.env.example"

if [ -f "$LOCAL_ENV" ]; then
  # shellcheck disable=SC1090
  . "$LOCAL_ENV"
fi

UDID=${DEVICE_UDID:-}
TEAM=${APPLE_TEAM_ID:-}
LABEL=${AGENT_LABEL:-me.thefeshin.reminders-iphone-refresh}
PROXY_PORT=${SIGNING_PROXY_PORT:-}
LOG="$HOME/Library/Logs/reminders-iphone-refresh.log"
WAIT_MINUTES=${WAIT_MINUTES:-15}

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

printf 'Waiting up to %s min for the iPhone (unlock it, same Wi-Fi, VPN off)...\n' "$WAIT_MINUTES"
# A paired phone on the same Wi-Fi often sits at "available (paired)" until
# something asks for it; querying its details opens the connection on demand.
phone_connected() {
  state=$(xcrun devicectl list devices 2>/dev/null | grep "$UDID" || true)
  case "$state" in
    *' connected '*) return 0 ;;
    *available*)
      xcrun devicectl device info details --device "$UDID" --timeout 20 >/dev/null 2>&1 || true
      xcrun devicectl list devices 2>/dev/null | grep "$UDID" | grep -q ' connected ' ;;
    *) return 1 ;;
  esac
}
i=0
until phone_connected; do
  i=$((i + 1))
  [ "$i" -gt $((WAIT_MINUTES * 6)) ] && { echo "TIMEOUT: phone not reachable"; exit 1; }
  sleep 10
done
tmp=$(mktemp)
xcrun devicectl device info details --device "$UDID" --json-output "$tmp" >/dev/null 2>&1 || true
transport=$(plutil -extract result.connectionProperties.transportType raw -o - "$tmp" 2>/dev/null || echo unknown)
rm -f "$tmp"
echo "Phone reachable after ~$((i * 10))s (transport: $transport)"

touch "$LOG"
start=$(wc -l < "$LOG")
if [ "${1:-}" = "--force" ]; then
  sh "$HERE/refresh-iphone.sh" --force >/dev/null 2>&1 || true
else
  launchctl kickstart -p "gui/$(id -u)/$LABEL" >/dev/null
  for _ in $(seq 1 60); do
    sleep 10
    tail -n +$((start + 1)) "$LOG" | grep -q -E 'Renewed and installed|Error:|not reachable|not due|another run' && break
  done
fi

echo "--- result"
tail -n +$((start + 1)) "$LOG" | grep -E '^20[0-9]{2}-[0-9]{2}-[0-9]{2} ' | tail -15
if [ -n "$PROXY_PORT" ]; then
  echo "--- proxy now: $(networksetup -getwebproxy Wi-Fi | head -1) / $(networksetup -getsecurewebproxy Wi-Fi | head -1)"
fi
