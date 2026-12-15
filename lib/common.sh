# shellcheck shell=bash
# Shared setup for the lead's commands: settings, state, logging.

FACTORY_DIR=${FACTORY_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
FACTORY_STATE=${FACTORY_STATE:-$HOME/.local/state/software-factory}
RUNS_DIR="$FACTORY_STATE/runs"

# load_settings [file]: KEY=VALUE lines; a variable already set wins.
load_settings() {
  local f=${1:-${FACTORY_ENV:-$FACTORY_DIR/factory.env}} line k v
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    [[ "$line" =~ ^[[:space:]]*([A-Z][A-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*[^[:space:]])?[[:space:]]*$ ]] || continue
    k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]:-}
    v=${v#\"}; v=${v%\"}
    [ -n "${!k+x}" ] || export "$k=$v"
  done <"$f"
}
load_settings

LOG_FILE=${LOG_FILE:-}
log() {
  local line
  line="$(date -u +%Y-%m-%dT%H:%M:%SZ) ${LOG_TAG:-factory}: $*"
  echo "$line" >&2
  [ -n "$LOG_FILE" ] && echo "$line" >>"$LOG_FILE"
  return 0
}
die() { log "error: $*"; exit 1; }

# trim_log <file> <lines>: keep the last lines of a log.
trim_log() {
  [ -f "$1" ] && [ "$(wc -l <"$1")" -gt "$2" ] && tail -n "$2" "$1" >"$1.tmp" && mv "$1.tmp" "$1"
  return 0
}

# Credentials bound to the lead after its shell started reach it only
# through discobox-access, so load them before anything talks to GitHub.
load_credentials() {
  command -v discobox-access >/dev/null 2>&1 || return 0
  eval "$(discobox-access env 2>/dev/null)" || log "discobox-access env failed"
}

# push_repo <owner/repo>: where runs of the repository push their branch,
# from FEATURE_FORKS (UPSTREAM=FORK pairs), or the repository itself.
push_repo() {
  local pair
  for pair in $(tr ',' ' ' <<<"${FEATURE_FORKS:-}"); do
    case $pair in
      "$1"=?*) printf '%s' "${pair#*=}"; return 0 ;;
    esac
  done
  printf '%s' "$1"
}

# ------------------------------------------------------------------ run state
#
# One directory per run under $RUNS_DIR/<run-id>/: state.json (the driver's
# own state), drive.log, drive.pid. The worker box keeps the run's work and
# its feature.* state; this is only what the lead needs to drive it.

run_dir() { printf '%s/%s' "$RUNS_DIR" "$1"; }

# rget <run-id> <key>: a value from state.json, or nothing.
rget() { jq -r --arg k "$2" '.[$k] // "" | tostring' "$(run_dir "$1")/state.json" 2>/dev/null; }

# rset <run-id> key=value...: merge values into state.json, atomically.
rset() {
  local id=$1 f args=() kv tmp; shift
  f="$(run_dir "$id")/state.json"
  [ -f "$f" ] || echo '{}' >"$f"
  for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
  tmp=$(mktemp "$f.XXXXXX") || return 1
  jq "${args[@]}" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + $ARGS.named | .updated_at = $now | del(.now)' "$f" >"$tmp" \
    && mv "$tmp" "$f"
}

# run_ids: every run the lead knows, oldest first.
run_ids() {
  local d
  for d in "$RUNS_DIR"/*/; do [ -d "$d" ] && d=${d%/} && printf '%s\n' "${d##*/}"; done | LC_ALL=C sort
}

# review_seen <repo> <pr>: record the PR's newest review and comment ids,
# the worker's own included, as seen: the poll's review watch starts a
# review run only on feedback newer than these.
review_seen() {
  local r c
  r=$(gh api "repos/$1/pulls/$2/reviews" --paginate --jq '.[].id' | sort -n | tail -n 1) || return 1
  c=$(gh api "repos/$1/issues/$2/comments" --paginate --jq '.[].id' | sort -n | tail -n 1) || return 1
  mkdir -p "$FACTORY_STATE/poll" && echo "${r:-0} ${c:-0}" >"$FACTORY_STATE/poll/review-${1//\//__}-$2"
}

# active_run_for <repo> <number>: the id of an unfinished run for the issue.
active_run_for() {
  local id
  for id in $(run_ids); do
    [ "$(rget "$id" repo)" = "$1" ] && [ "$(rget "$id" issue)" = "$2" ] || continue
    [ "$(rget "$id" status)" = finished ] && continue
    printf '%s' "$id"; return 0
  done
  return 1
}
