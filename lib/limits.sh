# shellcheck shell=bash
# Usage-limit handling, moved here from the Gas City wake order
# (my-city/assets/session-wake/wake.sh). The time helpers are unchanged.
# They try BSD date first and GNU date second, so they work on a Mac (the
# tests) and in the Linux lead box.

# is_limit_text <text>: Claude Code's usage-limit message.
is_limit_text() {
  case "$1" in *"hit your"*limit*|*"Usage limit reached"*) return 0 ;; *) return 1 ;; esac
}

# iso_epoch <2026-11-25T13:53:06.819Z>: UTC ISO timestamp to epoch seconds.
iso_epoch() {
  local s=${1%%.*}; s=${s%Z}
  date -j -u -f '%Y-%m-%dT%H:%M:%S' "$s" +%s 2>/dev/null || date -u -d "${s}Z" +%s 2>/dev/null
}

# local_epoch <tz> <YYYY-MM-DD> <HH:MM> : wall-clock time in tz to epoch.
local_epoch() {
  TZ=$1 date -j -f '%Y-%m-%d %H:%M:%S' "$2 $3:00" +%s 2>/dev/null \
    || TZ=$1 date -d "$2 $3:00" +%s 2>/dev/null
}

# reset_epoch <error text> <hit epoch>: when the limit resets, or nothing.
# Handles "resets 11am (Zone)", "resets 12:40pm (Zone)" and
# "resets Nov 26 at 3pm (Zone)". A time with no date is the first such
# wall-clock time after the error.
reset_epoch() {
  local text=$1 hit=$2 re when tz day clock h m ampm epoch year
  re='resets (([A-Z][a-z]{2}) ([0-9]{1,2}) at )?([0-9]{1,2})(:([0-9]{2}))?(am|pm) \(([A-Za-z_/+-]+)\)'
  [[ "$text" =~ $re ]] || return 0
  h=$((10#${BASH_REMATCH[4]})); m=${BASH_REMATCH[6]:-00}; ampm=${BASH_REMATCH[7]}; tz=${BASH_REMATCH[8]}
  [ "$ampm" = am ] && [ "$h" -eq 12 ] && h=0
  [ "$ampm" = pm ] && [ "$h" -lt 12 ] && h=$((h + 12))
  clock=$(printf '%02d:%s' "$h" "$m")
  if [ -n "${BASH_REMATCH[2]}" ]; then
    year=$(TZ=$tz date -r "$hit" +%Y 2>/dev/null || TZ=$tz date -d "@$hit" +%Y)
    day=$(date -j -f '%b %d %Y' "${BASH_REMATCH[2]} ${BASH_REMATCH[3]} $year" +%Y-%m-%d 2>/dev/null \
      || date -d "${BASH_REMATCH[2]} ${BASH_REMATCH[3]} $year" +%Y-%m-%d 2>/dev/null) || return 0
    epoch=$(local_epoch "$tz" "$day" "$clock") || return 0
    [ "$epoch" -lt "$hit" ] && epoch=$(local_epoch "$tz" "$((year + 1))-${day#*-}" "$clock")
  else
    day=$(TZ=$tz date -r "$hit" +%Y-%m-%d 2>/dev/null || TZ=$tz date -d "@$hit" +%Y-%m-%d) || return 0
    epoch=$(local_epoch "$tz" "$day" "$clock") || return 0
    # Same wall-clock time tomorrow (DST-safe enough for a wake-up).
    [ "$epoch" -le "$hit" ] && epoch=$((epoch + 86400))
  fi
  printf '%s' "$epoch"
}

# limit_wake_epoch <text> <hit-epoch>: when to tell the worker to carry on:
# the reset time plus FACTORY_LIMIT_GRACE, or the fallback after the hit.
limit_wake_epoch() {
  local reset
  reset=$(reset_epoch "$1" "$2")
  [ -n "$reset" ] || reset=$(( $2 + ${FACTORY_LIMIT_FALLBACK:-18300} ))
  printf '%s' $(( reset + ${FACTORY_LIMIT_GRACE:-120} ))
}
