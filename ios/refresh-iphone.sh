#!/bin/sh
set -eu

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PROJECT="$SCRIPT_DIR/WorkReminders.xcodeproj"
SCHEME="WorkReminders"
LOCAL_ENV="$SCRIPT_DIR/local.env"
LOCAL_ENV_EXAMPLE="$SCRIPT_DIR/local.env.example"

if [ -f "$LOCAL_ENV" ]; then
  # shellcheck disable=SC1090
  . "$LOCAL_ENV"
fi

BUNDLE_ID=${BUNDLE_ID:-me.thefeshin.work-reminders}
TEAM=${APPLE_TEAM_ID:-}
UDID=${DEVICE_UDID:-}
AGENT_LABEL=${AGENT_LABEL:-me.thefeshin.reminders-iphone-refresh}
PROXY_PORT=${SIGNING_PROXY_PORT:-}
PROXY_HOST=${SIGNING_PROXY_HOST:-}
if [ -n "$PROXY_PORT" ] && [ -z "$PROXY_HOST" ]; then
  PROXY_HOST="127.0.0.1"
fi

RENEW_BEFORE_HOURS=48
WARN_BEFORE_HOURS=24
PHONE_WAIT_SECONDS=90
PHONE_POLL_INTERVAL=5
PENDING_MIN_HOURS_LEFT=6
PENDING_MIN_GAIN_SECONDS=3600

DERIVED="$HOME/Library/Caches/reminders-iphone/build"
STATE="$HOME/Library/Application Support/reminders-iphone"
LOG="$HOME/Library/Logs/reminders-iphone-refresh.log"

APP_ID="$TEAM.$BUNDLE_ID"
PROFILES_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
APP_PATH="$DERIVED/Build/Products/Release-iphoneos/WorkReminders.app"
EMBEDDED_PROFILE="$APP_PATH/embedded.mobileprovision"
LOCK_DIR="$STATE/lock"
EXPIRY_FILE="$STATE/expiry"
PENDING_EXPIRY_FILE="$STATE/pending-expiry"
OLD_PROFILES_DIR="$STATE/old-profiles"
WARN_STAMP_FILE="$STATE/last-warn"

LOG_MAX_BYTES=1048576
LOG_KEEP_LINES=2000
LOCK_STALE_SECONDS=7200
WARN_THROTTLE_SECONDS=21600
OLD_PROFILES_KEEP=5

# -----------------------------------------------------------------------------
# Runtime flags & state
# -----------------------------------------------------------------------------
MODE="run"
FORCE=0
DRY_RUN=0

LOCK_ACQUIRED=0
PROXY_NEEDS_RESTORE=0
PROXY_SERVICE=""
ORIG_WEB_STATE=""
ORIG_SWEB_STATE=""
MOVED_PROFILES=""
EXPIRY_EPOCH=0
EXPIRY_SOURCE="none"
PENDING_STATUS="none"
PENDING_EXPIRY_EPOCH=0
PENDING_REASON=""
REUSE_PENDING=0
NOW=$(date '+%s')

# -----------------------------------------------------------------------------
# Usage & argument parsing
# -----------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: refresh-iphone.sh [--force] [--dry-run] [--status]

Options:
  (none)     Run renewal check; build if needed, wait for phone, and install
  --force    Skip the expiry check and force a renewal run
  --dry-run  Log decisions and print commands without making any changes
  --status   Print current expiry, pending build, phone reachability, and proxy state
  -h, --help Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --force)
      FORCE=1
      ;;
    --dry-run)
      DRY_RUN=1
      ;;
    --status)
      MODE="status"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

# -----------------------------------------------------------------------------
# Logging
# -----------------------------------------------------------------------------
init_log() {
  if [ "$DRY_RUN" -eq 1 ]; then
    return 0
  fi
  mkdir -p "$(dirname -- "$LOG")"
  if [ -f "$LOG" ]; then
    log_size=$(stat -f '%z' "$LOG" 2>/dev/null || printf '0')
    case "$log_size" in
      ''|*[!0-9]*) log_size=0 ;;
    esac
    if [ "$log_size" -gt "$LOG_MAX_BYTES" ]; then
      log_tmp="$LOG.tmp.$$"
      tail -n "$LOG_KEEP_LINES" "$LOG" > "$log_tmp"
      # Write in-place to preserve inode for launchd StandardOutPath/StandardErrorPath.
      cat "$log_tmp" > "$LOG"
      rm -f -- "$log_tmp"
    fi
  fi
}

log() {
  log_ts=$(date '+%Y-%m-%d %H:%M:%S')
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '%s [dry-run] %s\n' "$log_ts" "$1"
    return 0
  fi
  log_line="$log_ts $1"
  printf '%s\n' "$log_line"
  # Under our LaunchAgent, stdout is already redirected to $LOG.
  if [ "${XPC_SERVICE_NAME:-}" != "$AGENT_LABEL" ]; then
    printf '%s\n' "$log_line" >> "$LOG"
  fi
}

# -----------------------------------------------------------------------------
# Notifications
# -----------------------------------------------------------------------------
send_notification() {
  notif_msg=$1
  if [ "$DRY_RUN" -eq 1 ]; then
    log "would notify: $notif_msg"
    return 0
  fi
  osascript \
    -e 'on run argv' \
    -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' \
    "Reminders refresh" "$notif_msg" >/dev/null 2>&1 || true
}

is_within_warn_window() {
  if [ "$EXPIRY_EPOCH" -le 0 ]; then
    return 0
  fi
  now_check=$(date '+%s')
  warn_threshold=$((EXPIRY_EPOCH - WARN_BEFORE_HOURS * 3600))
  [ "$now_check" -ge "$warn_threshold" ]
}

notify_warning() {
  warn_msg=$1
  if [ "$DRY_RUN" -eq 1 ]; then
    log "would send throttled warning notification: $warn_msg"
    return 0
  fi
  now_warn=$(date '+%s')
  if [ -f "$WARN_STAMP_FILE" ]; then
    last_warn=$(cat "$WARN_STAMP_FILE" 2>/dev/null || true)
    case "$last_warn" in
      ''|*[!0-9]*) last_warn=0 ;;
    esac
    if [ "$((now_warn - last_warn))" -lt "$WARN_THROTTLE_SECONDS" ]; then
      log "Warning notification throttled (last sent $(( (now_warn - last_warn) / 60 ))m ago): $warn_msg"
      return 0
    fi
  fi
  send_notification "$warn_msg"
  mkdir -p "$STATE"
  printf '%s\n' "$now_warn" > "$WARN_STAMP_FILE"
}

notify_warning_if_due() {
  if is_within_warn_window; then
    notify_warning "$1"
  fi
}

# -----------------------------------------------------------------------------
# Cleanup & traps (lock + proxy + profile rollback)
# -----------------------------------------------------------------------------
restore_proxy() {
  if [ "$PROXY_NEEDS_RESTORE" -ne 1 ]; then
    return 0
  fi
  PROXY_NEEDS_RESTORE=0
  if [ -n "$PROXY_SERVICE" ] && [ -n "$ORIG_WEB_STATE" ] && [ -n "$ORIG_SWEB_STATE" ]; then
    log "Restoring proxy states on '$PROXY_SERVICE' (web=$ORIG_WEB_STATE, secureweb=$ORIG_SWEB_STATE)"
    networksetup -setwebproxystate "$PROXY_SERVICE" "$ORIG_WEB_STATE" >/dev/null 2>&1 || true
    networksetup -setsecurewebproxystate "$PROXY_SERVICE" "$ORIG_SWEB_STATE" >/dev/null 2>&1 || true
  fi
}

release_lock() {
  if [ "$LOCK_ACQUIRED" -ne 1 ]; then
    return 0
  fi
  LOCK_ACQUIRED=0
  rmdir "$LOCK_DIR" 2>/dev/null || rm -rf -- "$LOCK_DIR" 2>/dev/null || true
}

cleanup_resources() {
  restore_proxy
  restore_moved_profiles
  release_lock
}

on_exit() {
  exit_rc=$?
  trap - EXIT
  cleanup_resources
  exit "$exit_rc"
}

on_signal() {
  sig_rc=$1
  trap - EXIT INT TERM
  cleanup_resources
  exit "$sig_rc"
}

# -----------------------------------------------------------------------------
# Helpers: profiles, dates, pending build, device, proxy
# -----------------------------------------------------------------------------
profile_field() {
  security cms -D -i "$1" 2>/dev/null | plutil -extract "$2" raw -o - - 2>/dev/null
}

iso_to_epoch() {
  date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" '+%s' 2>/dev/null
}

format_local_time() {
  date -r "$1" '+%Y-%m-%d %H:%M:%S %Z'
}

read_profile_expiry_epoch() {
  rpe_iso=$(profile_field "$1" 'ExpirationDate' || true)
  [ -n "$rpe_iso" ] || return 1
  rpe_epoch=$(iso_to_epoch "$rpe_iso" || true)
  case "$rpe_epoch" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$rpe_epoch" -gt 0 ] || return 1
  printf '%s' "$rpe_epoch"
}

read_expiry() {
  EXPIRY_EPOCH=0
  EXPIRY_SOURCE="none"

  if [ -f "$EXPIRY_FILE" ]; then
    file_val=$(tr -d '[:space:]' < "$EXPIRY_FILE" 2>/dev/null || true)
    case "$file_val" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$file_val" -gt 0 ]; then
          EXPIRY_EPOCH=$file_val
          EXPIRY_SOURCE="state file ($EXPIRY_FILE)"
          return 0
        fi
        ;;
    esac
  fi

  if [ -d "$PROFILES_DIR" ]; then
    for prof in "$PROFILES_DIR"/*.mobileprovision; do
      [ -f "$prof" ] || continue
      prof_app_id=$(profile_field "$prof" 'Entitlements.application-identifier' || true)
      if [ "$prof_app_id" != "$APP_ID" ]; then
        continue
      fi
      prof_exp_epoch=$(read_profile_expiry_epoch "$prof" || true)
      case "$prof_exp_epoch" in
        ''|*[!0-9]*) continue ;;
      esac
      if [ "$prof_exp_epoch" -gt "$EXPIRY_EPOCH" ]; then
        EXPIRY_EPOCH=$prof_exp_epoch
        EXPIRY_SOURCE="cached profile ($(basename -- "$prof"))"
      fi
    done
  fi
}

inspect_pending_build() {
  PENDING_STATUS="none"
  PENDING_EXPIRY_EPOCH=0
  PENDING_REASON="no pending-expiry file"

  if [ ! -f "$PENDING_EXPIRY_FILE" ]; then
    return 0
  fi

  pend_val=$(tr -d '[:space:]' < "$PENDING_EXPIRY_FILE" 2>/dev/null || true)
  case "$pend_val" in
    ''|*[!0-9]*)
      PENDING_STATUS="invalid"
      PENDING_REASON="pending-expiry file is invalid"
      return 0
      ;;
  esac
  if [ "$pend_val" -le 0 ]; then
    PENDING_STATUS="invalid"
    PENDING_REASON="pending-expiry file is invalid"
    return 0
  fi
  PENDING_EXPIRY_EPOCH=$pend_val

  if [ ! -f "$EMBEDDED_PROFILE" ]; then
    PENDING_STATUS="missing_app"
    PENDING_REASON="built app embedded.mobileprovision is missing"
    return 0
  fi

  emb_epoch=$(read_profile_expiry_epoch "$EMBEDDED_PROFILE" || true)
  case "$emb_epoch" in
    ''|*[!0-9]*)
      PENDING_STATUS="invalid"
      PENDING_REASON="could not read ExpirationDate from embedded.mobileprovision"
      return 0
      ;;
  esac

  if [ "$emb_epoch" -ne "$PENDING_EXPIRY_EPOCH" ]; then
    PENDING_STATUS="mismatch"
    PENDING_REASON="embedded profile expiry ($emb_epoch) does not match pending-expiry ($PENDING_EXPIRY_EPOCH)"
    return 0
  fi

  min_left_sec=$((PENDING_MIN_HOURS_LEFT * 3600))
  if [ "$((PENDING_EXPIRY_EPOCH - NOW))" -lt "$min_left_sec" ]; then
    PENDING_STATUS="expiring_soon"
    PENDING_REASON="pending build has fewer than ${PENDING_MIN_HOURS_LEFT}h left"
    return 0
  fi

  if [ "$PENDING_EXPIRY_EPOCH" -le "$((EXPIRY_EPOCH + PENDING_MIN_GAIN_SECONDS))" ]; then
    PENDING_STATUS="not_newer"
    PENDING_REASON="pending build expiry is not more than 1h later than current expiry"
    return 0
  fi

  PENDING_STATUS="reusable"
  PENDING_REASON="valid pending build"
}

phone_is_reachable() {
  xcrun devicectl list devices 2>/dev/null | awk -v udid="$UDID" '
    {
      pos = index($0, udid)
      if (pos > 0) {
        rest = substr($0, pos + length(udid))
        if (rest ~ /(^|[[:space:]])connected([[:space:]]|$)/) {
          found = 1
          exit
        }
      }
    }
    END { exit (found ? 0 : 1) }
  '
}

wait_for_phone() {
  wait_start=$(date +%s)
  wait_logged=0
  while :; do
    if phone_is_reachable; then
      return 0
    fi
    # A paired phone on the same Wi-Fi often stays "available (paired)" until a
    # client asks for it; querying its details opens the connection on demand.
    xcrun devicectl device info details --device "$UDID" --timeout 15 >/dev/null 2>&1 || true
    if phone_is_reachable; then
      return 0
    fi
    if [ $(( $(date +%s) - wait_start )) -ge "$PHONE_WAIT_SECONDS" ]; then
      return 1
    fi
    if [ "$wait_logged" -eq 0 ]; then
      log "Phone $UDID not yet connected; probing every ${PHONE_POLL_INTERVAL}s for up to ${PHONE_WAIT_SECONDS}s"
      wait_logged=1
    fi
    sleep "$PHONE_POLL_INTERVAL"
  done
}

proxy_is_listening() {
  proxy_pids=$(lsof -nP -iTCP:"$PROXY_PORT" -sTCP:LISTEN -t 2>/dev/null || true)
  [ -n "$proxy_pids" ]
}

get_default_interface() {
  route -n get default 2>/dev/null | awk '/interface:/ { print $2; exit }'
}

get_service_for_interface() {
  networksetup -listnetworkserviceorder 2>/dev/null | awk -v dev="$1" '
    /^\([0-9]+\) / {
      svc = $0
      sub(/^\([0-9]+\) /, "", svc)
      next
    }
    /^\(\*\) / {
      svc = ""
      next
    }
    svc != "" && index($0, ", Device: " dev ")") > 0 {
      print svc
      exit
    }
  '
}

proxy_field() {
  printf '%s\n' "$1" | awk -F': ' -v key="$2" '$1 == key { print $2; exit }'
}

enabled_to_state() {
  case "$1" in
    Yes) printf 'on' ;;
    No)  printf 'off' ;;
    *)   return 1 ;;
  esac
}

inspect_proxy() {
  PROXY_IFACE=$(get_default_interface || true)
  PROXY_SERVICE=""
  WEB_ENABLED=""
  WEB_SERVER=""
  WEB_PORT=""
  SWEB_ENABLED=""
  SWEB_SERVER=""
  SWEB_PORT=""
  ORIG_WEB_STATE=""
  ORIG_SWEB_STATE=""

  if [ -z "$PROXY_IFACE" ]; then
    return 1
  fi
  PROXY_SERVICE=$(get_service_for_interface "$PROXY_IFACE" || true)
  if [ -z "$PROXY_SERVICE" ]; then
    return 1
  fi

  web_out=$(networksetup -getwebproxy "$PROXY_SERVICE" 2>/dev/null || true)
  sweb_out=$(networksetup -getsecurewebproxy "$PROXY_SERVICE" 2>/dev/null || true)

  WEB_ENABLED=$(proxy_field "$web_out" 'Enabled' || true)
  WEB_SERVER=$(proxy_field "$web_out" 'Server' || true)
  WEB_PORT=$(proxy_field "$web_out" 'Port' || true)

  SWEB_ENABLED=$(proxy_field "$sweb_out" 'Enabled' || true)
  SWEB_SERVER=$(proxy_field "$sweb_out" 'Server' || true)
  SWEB_PORT=$(proxy_field "$sweb_out" 'Port' || true)

  ORIG_WEB_STATE=$(enabled_to_state "$WEB_ENABLED" || true)
  ORIG_SWEB_STATE=$(enabled_to_state "$SWEB_ENABLED" || true)
  return 0
}

prune_old_profiles() {
  [ -d "$OLD_PROFILES_DIR" ] || return 0
  # Collect mtime and path for all .mobileprovision files in $OLD_PROFILES_DIR, newest first.
  old_list=""
  for old_f in "$OLD_PROFILES_DIR"/*.mobileprovision; do
    [ -f "$old_f" ] || continue
    old_mtime=$(stat -f '%m' "$old_f" 2>/dev/null || printf '0')
    old_list="${old_list}${old_mtime} ${old_f}
"
  done
  [ -n "$old_list" ] || return 0

  printf '%s' "$old_list" | sort -rn | awk -v keep="$OLD_PROFILES_KEEP" 'NR > keep { sub(/^[0-9]+ /, ""); print }' | while IFS= read -r entry_path; do
    [ -n "$entry_path" ] || continue
    rm -f -- "$entry_path"
  done
}

restore_moved_profiles() {
  [ -n "$MOVED_PROFILES" ] || return 0
  printf '%s\n' "$MOVED_PROFILES" | while IFS= read -r moved_name; do
    [ -n "$moved_name" ] || continue
    if [ -f "$OLD_PROFILES_DIR/$moved_name" ]; then
      mv -- "$OLD_PROFILES_DIR/$moved_name" "$PROFILES_DIR/$moved_name" || true
      log "Restored profile back to cache: $moved_name"
    fi
  done
  MOVED_PROFILES=""
}

# -----------------------------------------------------------------------------
# --status mode
# -----------------------------------------------------------------------------
run_status() {
  read_expiry
  if [ "$EXPIRY_EPOCH" -gt 0 ]; then
    exp_local=$(format_local_time "$EXPIRY_EPOCH")
    diff_sec=$((EXPIRY_EPOCH - NOW))
    hours_left=$(awk -v d="$diff_sec" 'BEGIN { printf "%.1f", d / 3600 }')
    if [ "$diff_sec" -le 0 ]; then
      printf 'Expiry:           %s (expired; source: %s)\n' "$exp_local" "$EXPIRY_SOURCE"
    else
      printf 'Expiry:           %s (source: %s)\n' "$exp_local" "$EXPIRY_SOURCE"
    fi
    printf 'Hours left:       %sh\n' "$hours_left"
  else
    printf 'Expiry:           unknown / none found\n'
    printf 'Hours left:       0.0h\n'
  fi

  inspect_pending_build
  if [ "$PENDING_EXPIRY_EPOCH" -gt 0 ]; then
    pend_local=$(format_local_time "$PENDING_EXPIRY_EPOCH")
    pend_hours=$(awk -v d="$((PENDING_EXPIRY_EPOCH - NOW))" 'BEGIN { printf "%.1f", d / 3600 }')
    if [ "$PENDING_STATUS" = "reusable" ]; then
      printf 'Pending build:    %s (%sh left; reusable)\n' "$pend_local" "$pend_hours"
    else
      printf 'Pending build:    %s (%sh left; ignored: %s)\n' "$pend_local" "$pend_hours" "$PENDING_REASON"
    fi
  else
    printf 'Pending build:    none\n'
  fi

  if phone_is_reachable; then
    printf 'Phone (%s): reachable (connected)\n' "$UDID"
  else
    printf 'Phone (%s): unreachable\n' "$UDID"
  fi

  if [ -n "$PROXY_PORT" ]; then
    if inspect_proxy; then
      printf 'Proxy service:    %s (%s)\n' "$PROXY_SERVICE" "$PROXY_IFACE"
      printf 'Web proxy:        Enabled=%s (%s:%s)\n' \
        "${WEB_ENABLED:-unknown}" "${WEB_SERVER:-none}" "${WEB_PORT:-none}"
      printf 'Secure web proxy: Enabled=%s (%s:%s)\n' \
        "${SWEB_ENABLED:-unknown}" "${SWEB_SERVER:-none}" "${SWEB_PORT:-none}"
    else
      printf 'Proxy service:    not found (default interface: %s)\n' "${PROXY_IFACE:-none}"
    fi
  else
    printf 'Signing proxy:    disabled\n'
  fi
}

validate_config() {
  missing_vars=""
  if [ -z "$UDID" ]; then
    missing_vars="DEVICE_UDID"
  fi
  if [ -z "$TEAM" ]; then
    missing_vars="${missing_vars:+$missing_vars, }APPLE_TEAM_ID"
  fi
  if [ -n "$missing_vars" ]; then
    cfg_err="missing required configuration ($missing_vars). Copy $LOCAL_ENV_EXAMPLE to $LOCAL_ENV and fill in your values."
    if [ "$MODE" = "status" ]; then
      printf 'Error: %s\n' "$cfg_err" >&2
    else
      init_log
      log "Error: $cfg_err"
      notify_warning "Reminders refresh failed: missing $missing_vars in ios/local.env."
    fi
    exit 1
  fi
}

validate_config

if [ "$MODE" = "status" ]; then
  run_status
  exit 0
fi

# -----------------------------------------------------------------------------
# Normal / --dry-run / --force run
# -----------------------------------------------------------------------------

# Step 1: Logging
init_log
trap 'on_exit' EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

# Step 2: Lock
if [ "$DRY_RUN" -eq 1 ]; then
  if [ -d "$LOCK_DIR" ]; then
    lock_mtime=$(stat -f '%m' "$LOCK_DIR" 2>/dev/null || printf '%s' "$NOW")
    lock_age=$((NOW - lock_mtime))
    if [ "$lock_age" -gt "$LOCK_STALE_SECONDS" ]; then
      log "Stale lock exists (${lock_age}s old); would remove and acquire: $LOCK_DIR"
    else
      log "another run in progress (lock age ${lock_age}s); would exit 0"
      exit 0
    fi
  else
    log "would acquire lock: mkdir \"$LOCK_DIR\""
  fi
else
  mkdir -p "$STATE"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    lock_mtime=$(stat -f '%m' "$LOCK_DIR" 2>/dev/null || printf '%s' "$NOW")
    lock_age=$((NOW - lock_mtime))
    if [ "$lock_age" -gt "$LOCK_STALE_SECONDS" ]; then
      log "Removing stale lock (${lock_age}s old): $LOCK_DIR"
      rm -rf -- "$LOCK_DIR"
      if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        log "another run in progress"
        exit 0
      fi
    else
      log "another run in progress"
      exit 0
    fi
  fi
  LOCK_ACQUIRED=1
fi

# Step 3: Expiry (must be the first expensive check)
read_expiry
if [ "$EXPIRY_EPOCH" -gt 0 ]; then
  EXPIRY_LOCAL=$(format_local_time "$EXPIRY_EPOCH")
  RENEW_THRESHOLD=$((EXPIRY_EPOCH - RENEW_BEFORE_HOURS * 3600))
  HOURS_LEFT=$(awk -v d="$((EXPIRY_EPOCH - NOW))" 'BEGIN { printf "%.1f", d / 3600 }')
  if [ "$NOW" -lt "$RENEW_THRESHOLD" ] && [ "$FORCE" -ne 1 ]; then
    log "not due, expires $EXPIRY_LOCAL (${HOURS_LEFT}h left, source: $EXPIRY_SOURCE)"
    exit 0
  fi
  if [ "$FORCE" -eq 1 ]; then
    log "Forcing renewal (--force); current expiry is $EXPIRY_LOCAL (${HOURS_LEFT}h left, source: $EXPIRY_SOURCE)"
  else
    log "Renewal due; expires $EXPIRY_LOCAL (${HOURS_LEFT}h left, source: $EXPIRY_SOURCE)"
  fi
else
  EXPIRY_LOCAL="now (no profile found)"
  log "No existing expiry or matching profile found; treating as expired"
fi

# Step 4: Reuse valid pending build, or build a fresh one first (does not need phone)
inspect_pending_build
if [ "$PENDING_STATUS" = "reusable" ]; then
  REUSE_PENDING=1
  PENDING_LOCAL=$(format_local_time "$PENDING_EXPIRY_EPOCH")
  log "reusing pending build (profile expires $PENDING_LOCAL)"
else
  log "Pending build check: $PENDING_REASON; will build"
fi

if [ "$REUSE_PENDING" -ne 1 ]; then
  if [ -n "$PROXY_PORT" ]; then
    # 4a: Signing proxy listener
    if ! proxy_is_listening; then
      log "Error: no listener on TCP port $PROXY_PORT (signing proxy not running)"
      notify_warning_if_due "Reminders refresh failed: signing proxy is not listening on port $PROXY_PORT."
      exit 1
    fi
    log "Verified proxy listener on TCP port $PROXY_PORT"

    # 4b: Proxy service & saved host/port verification
    if ! inspect_proxy; then
      log "Error: could not resolve default-route network service (interface: ${PROXY_IFACE:-none})"
      notify_warning "Reminders refresh aborted: could not determine default network service for proxy."
      exit 1
    fi

    if [ "$WEB_SERVER" != "$PROXY_HOST" ] || [ "$WEB_PORT" != "$PROXY_PORT" ] || \
       [ "$SWEB_SERVER" != "$PROXY_HOST" ] || [ "$SWEB_PORT" != "$PROXY_PORT" ] || \
       [ -z "$ORIG_WEB_STATE" ] || [ -z "$ORIG_SWEB_STATE" ]; then
      log "Error: proxy settings on '$PROXY_SERVICE' do not match expected $PROXY_HOST:$PROXY_PORT (web=${WEB_SERVER:-none}:${WEB_PORT:-none} Enabled=${WEB_ENABLED:-unknown}, secureweb=${SWEB_SERVER:-none}:${SWEB_PORT:-none} Enabled=${SWEB_ENABLED:-unknown}); aborting without changes"
      notify_warning "Reminders refresh aborted: proxy config on $PROXY_SERVICE does not match $PROXY_HOST:$PROXY_PORT."
      exit 1
    fi
    log "Proxy service '$PROXY_SERVICE' ($PROXY_IFACE) verified ($PROXY_HOST:$PROXY_PORT; web=$ORIG_WEB_STATE, secureweb=$ORIG_SWEB_STATE)"
  fi

  # 4c: Move matching cached profiles into $STATE/old-profiles/
  if [ "$DRY_RUN" -eq 1 ]; then
    matched_any=0
    log "would run: mkdir -p \"$OLD_PROFILES_DIR\""
    if [ -d "$PROFILES_DIR" ]; then
      for prof in "$PROFILES_DIR"/*.mobileprovision; do
        [ -f "$prof" ] || continue
        prof_app_id=$(profile_field "$prof" 'Entitlements.application-identifier' || true)
        if [ "$prof_app_id" = "$APP_ID" ]; then
          matched_any=1
          log "would run: mv -- \"$prof\" \"$OLD_PROFILES_DIR/$(basename -- "$prof")\""
        fi
      done
    fi
    if [ "$matched_any" -eq 0 ]; then
      log "No matching cached profiles found in \"$PROFILES_DIR\" to move"
    else
      log "would prune \"$OLD_PROFILES_DIR\" to keep at most $OLD_PROFILES_KEEP newest profiles"
    fi
  else
    mkdir -p "$OLD_PROFILES_DIR"
    if [ -d "$PROFILES_DIR" ]; then
      for prof in "$PROFILES_DIR"/*.mobileprovision; do
        [ -f "$prof" ] || continue
        prof_app_id=$(profile_field "$prof" 'Entitlements.application-identifier' || true)
        if [ "$prof_app_id" = "$APP_ID" ]; then
          prof_base=$(basename -- "$prof")
          mv -- "$prof" "$OLD_PROFILES_DIR/$prof_base"
          log "Moved cached profile to archive: $prof_base"
          if [ -z "$MOVED_PROFILES" ]; then
            MOVED_PROFILES="$prof_base"
          else
            MOVED_PROFILES="${MOVED_PROFILES}
${prof_base}"
          fi
        fi
      done
    fi
  fi

  # 4d: Optional proxy on, then build, then restore proxy immediately
  if [ "$DRY_RUN" -eq 1 ]; then
    if [ -n "$PROXY_PORT" ]; then
      log "would run: networksetup -setwebproxystate \"$PROXY_SERVICE\" on"
      log "would run: networksetup -setsecurewebproxystate \"$PROXY_SERVICE\" on"
    fi
    log "would run: xcodebuild -project \"$PROJECT\" -scheme \"$SCHEME\" -configuration Release -destination 'generic/platform=iOS' -derivedDataPath \"$DERIVED\" -allowProvisioningUpdates build >> \"$LOG\" 2>&1"
    if [ -n "$PROXY_PORT" ]; then
      log "would run: networksetup -setwebproxystate \"$PROXY_SERVICE\" $ORIG_WEB_STATE"
      log "would run: networksetup -setsecurewebproxystate \"$PROXY_SERVICE\" $ORIG_SWEB_STATE"
    fi
    log "would read ExpirationDate from \"$EMBEDDED_PROFILE\" and write epoch to \"$PENDING_EXPIRY_FILE\""
  else
    if [ -n "$PROXY_PORT" ]; then
      PROXY_NEEDS_RESTORE=1
      log "Enabling web and secure-web proxy on '$PROXY_SERVICE'"
      networksetup -setwebproxystate "$PROXY_SERVICE" on
      networksetup -setsecurewebproxystate "$PROXY_SERVICE" on
    fi

    log "Running xcodebuild for scheme '$SCHEME' (output appended to $LOG)"
    build_rc=0
    xcodebuild \
      -project "$PROJECT" \
      -scheme "$SCHEME" \
      -configuration Release \
      -destination 'generic/platform=iOS' \
      -derivedDataPath "$DERIVED" \
      -allowProvisioningUpdates \
      build >> "$LOG" 2>&1 || build_rc=$?

    # Restore proxy immediately after build finishes, before waiting/installing.
    restore_proxy

    if [ "$build_rc" -ne 0 ]; then
      log "Error: xcodebuild failed with exit code $build_rc"
      restore_moved_profiles
      notify_warning_if_due "Reminders refresh failed: xcodebuild exited with code $build_rc. Check $LOG."
      exit 1
    fi
    log "xcodebuild succeeded"
    MOVED_PROFILES=""
    prune_old_profiles

    if [ ! -f "$EMBEDDED_PROFILE" ]; then
      log "Error: built app embedded profile not found at $EMBEDDED_PROFILE"
      notify_warning_if_due "Reminders refresh failed: built app missing at $APP_PATH."
      exit 1
    fi

    PENDING_EXPIRY_EPOCH=$(read_profile_expiry_epoch "$EMBEDDED_PROFILE" || true)
    case "$PENDING_EXPIRY_EPOCH" in
      ''|*[!0-9]*)
        log "Error: build succeeded, but failed to parse ExpirationDate from $EMBEDDED_PROFILE"
        notify_warning_if_due "Reminders refresh failed: could not read built profile expiry."
        exit 1
        ;;
    esac

    mkdir -p "$STATE"
    printf '%s\n' "$PENDING_EXPIRY_EPOCH" > "$PENDING_EXPIRY_FILE.tmp.$$"
    mv -- "$PENDING_EXPIRY_FILE.tmp.$$" "$PENDING_EXPIRY_FILE"
    PENDING_LOCAL=$(format_local_time "$PENDING_EXPIRY_EPOCH")
    log "Recorded pending build expiry: $PENDING_LOCAL (epoch $PENDING_EXPIRY_EPOCH)"
  fi
fi

# Step 5: Wait for the phone to appear as connected (poll every 5s up to 90s)
if [ "$DRY_RUN" -eq 1 ]; then
  if phone_is_reachable; then
    log "Phone $UDID is currently reachable (connected)"
  else
    log "Phone $UDID is currently unreachable; in live run would poll every ${PHONE_POLL_INTERVAL}s for up to ${PHONE_WAIT_SECONDS}s (and exit 0 keeping pending build if still unreachable)"
  fi
else
  if ! wait_for_phone; then
    log "Phone $UDID is not reachable after waiting ${PHONE_WAIT_SECONDS}s; keeping pending build for next run"
    notify_warning_if_due "Reminders on iPhone expires $EXPIRY_LOCAL. Put the iPhone on the Mac's Wi-Fi (VPN off) or plug it in."
    exit 0
  fi
  log "Phone $UDID is reachable (connected)"
fi

# Step 6: Install with devicectl (retry once after waiting for phone on failure)
if [ "$DRY_RUN" -eq 1 ]; then
  log "would run: xcrun devicectl device install app --device \"$UDID\" \"$APP_PATH\""
  log "on install failure: would wait up to ${PHONE_WAIT_SECONDS}s (every ${PHONE_POLL_INTERVAL}s) for phone $UDID and retry install once"
  log "would write pending expiry epoch to \"$EXPIRY_FILE\" and remove \"$PENDING_EXPIRY_FILE\""
  log "would notify: Reminders on iPhone renewed until <new expiry>"
  log "would release lock: rmdir \"$LOCK_DIR\""
  exit 0
fi

if [ ! -d "$APP_PATH" ]; then
  log "Error: built app not found at $APP_PATH"
  notify_warning_if_due "Reminders refresh failed: built app missing at $APP_PATH."
  exit 1
fi

log "Installing $APP_PATH onto device $UDID"
install_rc=0
xcrun devicectl device install app --device "$UDID" "$APP_PATH" >> "$LOG" 2>&1 || install_rc=$?
if [ "$install_rc" -ne 0 ]; then
  log "devicectl install failed with exit code $install_rc; waiting up to ${PHONE_WAIT_SECONDS}s for phone $UDID before retrying once"
  if ! wait_for_phone; then
    log "Error: phone $UDID not reachable for install retry after ${PHONE_WAIT_SECONDS}s; keeping pending build for next run"
    notify_warning_if_due "Reminders refresh failed: install failed (exit $install_rc) and phone was unreachable for retry."
    exit 1
  fi
  log "Phone $UDID is reachable again; retrying install"
  install_rc=0
  xcrun devicectl device install app --device "$UDID" "$APP_PATH" >> "$LOG" 2>&1 || install_rc=$?
  if [ "$install_rc" -ne 0 ]; then
    log "Error: devicectl install retry failed with exit code $install_rc"
    notify_warning_if_due "Reminders refresh failed: install onto iPhone exited with code $install_rc."
    exit 1
  fi
fi

mkdir -p "$STATE"
printf '%s\n' "$PENDING_EXPIRY_EPOCH" > "$EXPIRY_FILE.tmp.$$"
mv -- "$EXPIRY_FILE.tmp.$$" "$EXPIRY_FILE"
rm -f -- "$PENDING_EXPIRY_FILE" "$WARN_STAMP_FILE"

new_exp_local=$(format_local_time "$PENDING_EXPIRY_EPOCH")
log "Renewed and installed Reminders on iPhone; new expiry: $new_exp_local (epoch $PENDING_EXPIRY_EPOCH)"
send_notification "Reminders on iPhone renewed until $new_exp_local"
