#!/bin/bash
# <xbar.title>Work reminders</xbar.title>
# <xbar.desc>Work follow-ups kept out of Apple Reminders.</xbar.desc>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
# <swiftbar.hideSwiftBar>true</swiftbar.hideSwiftBar>
# <swiftbar.refreshOnOpen>true</swiftbar.refreshOnOpen>

# One reminder per line, tab-separated:
#   id <TAB> due "YYYY-MM-DD HH:MM" <TAB> title <TAB> details
# Details are split into paragraphs on " ;; ". A paragraph wrapped in backticks (`...`) is code:
# it is shown in a monospaced font and copied to the clipboard when clicked. Don't use "|" in
# titles or details: SwiftBar reads it as the start of item parameters.
# SwiftBar's own items (refresh, preferences, quit) are hidden; Option-click the bell for them.
DATA_DIR="$HOME/.config/work-reminders"
DATA="$DATA_DIR/reminders.tsv"
NOTIFIED="$DATA_DIR/notified"
SELF="$0"
TAB=$'\t'
WRAP_WIDTH=60
CODE_LENGTH=64

# macOS system colors as light,dark pairs.
RED='#FF3B30,#FF453A'
ORANGE='#FF9500,#FF9F0A'
GREEN='#34C759,#30D158'
GRAY='#8E8E93,#98989D'

mkdir -p "$DATA_DIR"
touch "$DATA" "$NOTIFIED"

# notify <title> <message> [sound]
notify() {
  osascript - "$@" >/dev/null 2>&1 <<'EOF'
on run argv
  if (count of argv) > 2 then
    display notification (item 2 of argv) with title (item 1 of argv) sound name (item 3 of argv)
  else
    display notification (item 2 of argv) with title (item 1 of argv)
  end if
end run
EOF
}

# Paragraph <n> (1-based, counting empty ones) of reminder <id>'s details.
detail_paragraph() {
  awk -F'\t' -v id="$1" -v n="$2" \
    '$1 == id { c = split($4, p, " ;; "); if (n >= 1 && n <= c) print p[n]; exit }' "$DATA"
}

case "$1" in
  done)
    [ -n "$2" ] || exit 1
    awk -F'\t' -v id="$2" '$1 != id' "$DATA" > "$DATA.tmp" && mv "$DATA.tmp" "$DATA"
    awk -v id="$2" '$0 != id' "$NOTIFIED" > "$NOTIFIED.tmp" && mv "$NOTIFIED.tmp" "$NOTIFIED"
    exit 0
    ;;
  copy)
    text=$(detail_paragraph "$2" "$3")
    text=${text#\`}
    text=${text%\`}
    [ -n "$text" ] || exit 1
    printf '%s' "$text" | pbcopy
    notify "Copied to clipboard" "$text"
    exit 0
    ;;
esac

now=$(date '+%Y-%m-%d %H:%M')
now_epoch=$(date +%s)
today=$(date '+%Y-%m-%d')
tomorrow=$(date -v+1d '+%Y-%m-%d')
week_end=$(date -v+6d '+%Y-%m-%d')

to_epoch() {
  date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null
}

# Short due label for the item's badge: "Now", "2h overdue", "in 40m", "Today 16:00",
# "Tomorrow 16:00", "Wed 16:00", "Jan 5".
due_label() {
  local when=$1 day=${1%% *} time=${1#* } t mins
  t=$(to_epoch "$when") || { printf '%s' "$when"; return; }
  if [[ ! "$when" > "$now" ]]; then
    mins=$(( (now_epoch - t) / 60 ))
    if [ "$mins" -lt 1 ]; then printf 'Now'
    elif [ "$mins" -lt 60 ]; then printf '%dm overdue' "$mins"
    elif [ "$mins" -lt 1440 ]; then printf '%dh overdue' $(( mins / 60 ))
    else printf '%dd overdue' $(( mins / 1440 )); fi
    return
  fi
  mins=$(( (t - now_epoch + 59) / 60 ))
  if [ "$mins" -lt 60 ]; then printf 'in %dm' "$mins"
  elif [ "$day" = "$today" ]; then printf 'Today %s' "$time"
  elif [ "$day" = "$tomorrow" ]; then printf 'Tomorrow %s' "$time"
  elif [[ ! "$day" > "$week_end" ]]; then date -j -f '%Y-%m-%d %H:%M:%S' "$when:00" '+%a %H:%M'
  else date -j -f '%Y-%m-%d %H:%M:%S' "$when:00" '+%b %d' | sed 's/ 0/ /'; fi
}

valid() { awk -F'\t' 'NF >= 3 && $1 != "" && $3 != ""' "$DATA"; }
total=$(valid | grep -c .)
due=$(valid | awk -F'\t' -v now="$now" '$2 <= now' | grep -c .)
upcoming=$(( total - due ))

# Notify once per reminder when it comes due.
valid | awk -F'\t' -v now="$now" '$2 <= now { print $1 "\t" $3 }' |
  while IFS="$TAB" read -r id title; do
    if ! grep -qxF "$id" "$NOTIFIED"; then
      notify "Work reminder" "$title" "Glass"
      echo "$id" >> "$NOTIFIED"
    fi
  done

# Menu bar: a red bell with the count while something is due, a plain bell otherwise.
if [ "$due" -gt 0 ]; then
  echo "$due | sfimage=bell.badge.fill sfcolor=$RED"
else
  echo " | sfimage=bell"
fi
echo "---"

echo "**Work reminders** | md=true size=13"
if [ "$total" -eq 0 ]; then
  echo "Nothing scheduled | size=11 color=$GRAY"
elif [ "$due" -gt 0 ] && [ "$upcoming" -gt 0 ]; then
  echo "$due due · $upcoming upcoming | size=11 color=$GRAY"
elif [ "$due" -gt 0 ]; then
  echo "$due due | size=11 color=$GRAY"
else
  echo "$upcoming upcoming | size=11 color=$GRAY"
fi
echo "---"

[ "$total" -eq 0 ] && echo "All caught up | sfimage=checkmark.circle sfcolor=$GREEN"

section=""
valid | sort -t "$TAB" -k2,2 | while IFS="$TAB" read -r id when title details; do
  if [[ ! "$when" > "$now" ]]; then
    state="Due"
    icon="exclamationmark.circle.fill"
    color=$RED
  else
    state="Upcoming"
    t=$(to_epoch "$when")
    if [ -n "$t" ] && [ $(( t - now_epoch )) -lt 86400 ]; then
      icon="clock.fill"
      color=$ORANGE
    else
      icon="calendar"
      color=$GRAY
    fi
  fi

  if [ "$state" != "$section" ]; then
    [ -n "$section" ] && echo "---"
    echo "$state | size=11 color=$GRAY"
    section=$state
  fi

  echo "$title | sfimage=$icon sfcolor=$color badge=\"$(due_label "$when")\""

  awk -v s="$details" \
    'BEGIN { n = split(s, p, " ;; "); for (i = 1; i <= n; i++) if (p[i] != "") print i "\t" p[i] }' |
    while IFS="$TAB" read -r i para; do
      if [[ "$para" == \`*\` ]]; then
        code=${para#\`}
        code=${code%\`}
        echo "--$code | font=Menlo size=11 sfimage=doc.on.doc sfcolor=$GRAY length=$CODE_LENGTH bash=\"$SELF\" param1=copy param2=$id param3=$i terminal=false"
      else
        printf '%s\n' "$para" | fold -s -w "$WRAP_WIDTH" | sed 's/ *$//' |
          while IFS= read -r line; do echo "--$line | size=12"; done
      fi
    done
  [ -n "$details" ] && echo "-----"
  echo "--Mark done | sfimage=checkmark.circle sfcolor=$GREEN bash=\"$SELF\" param1=done param2=$id terminal=false refresh=true"
done

echo "---"
echo "Edit reminders… | sfimage=square.and.pencil bash=/usr/bin/open param1=-t param2=\"$DATA\" terminal=false"
