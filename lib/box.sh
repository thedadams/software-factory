# shellcheck shell=bash
# Everything the lead does to a worker box goes through these wrappers, so
# the discobox CLI is named in one place (and the tests stub it).
#
# Written against the discobox CLI reference (docs/public/cli.md, main,
# 2026-11-30) and checked against the installed v0.19.5, whose `run` has no
# --name, --cpu-vcpus or --memory: boxes are named with `discobox rename`
# after they are made, and sized by their pool. One shape the reference does
# not spell out is marked ASSUMED: that `discobox exec` keeps stdout and
# stderr apart when no PTY is allocated.

# The scripts run in the box are single-quoted on purpose: their $variables
# expand there, not here.
# shellcheck disable=SC2016

DISCOBOX=${DISCOBOX:-discobox}
RUN_HOME_DIR=feature-run   # the worker's run directory, under its home

# box_create <run-id> <repo> <number> <issue-url> <pr-mode> <workflow>
# <adr-review>: create the worker box with no prompt (its harness starts
# idle), and print its id.
box_create() {
  local id=$1 repo=$2 num=$3 url=$4 pr_mode=$5 workflow=${6:-feature} adr=${7:-never} out box args=() push
  push=$(push_repo "$repo")
  args=(run -d -o json
    --description "$workflow-from-issue for $url (run $id)"
    --tag feature.run --tag "feature.run_id=$id" --tag "feature.repo=$repo"
    --tag "feature.issue=$num" --tag "feature.workflow=$workflow" --tag feature.phase=starting
    --skills "$FACTORY_DIR/worker-skills"
    -e "FEATURE_ISSUE_URL=$url"
    -e "FEATURE_PR_MODE=$pr_mode"
    -e "FEATURE_VCS=${FEATURE_VCS:-auto}"
    -e "FEATURE_BASE_BRANCH=${FEATURE_BASE_BRANCH:-}"
    -e "FEATURE_PUSH_REPO=$push"
    -e "FEATURE_VERIFY_COMMAND=${FEATURE_VERIFY_COMMAND:-}"
    -e "FEATURE_REQUIRED_LABELS=${FEATURE_REQUIRED_LABELS:-}"
    -e "FEATURE_ISSUE_COMMENTS=${FEATURE_ISSUE_COMMENTS:-true}"
    -e "FEATURE_WORKFLOW=$workflow"
    -e "FEATURE_ADR_REVIEW=$adr"
    -e "FEATURE_RUN_ID=$id")
  # GitHub: the worker's role, narrowed to this repository. TypeSafe: only
  # its API host. The lead can bind only what it was delegated.
  # Unset means the default secret name; set to empty binds nothing.
  local gh_secret=${FACTORY_GITHUB_SECRET-factory-github} ts_secret=${FACTORY_TYPESAFE_SECRET-factory-typesafe}
  [ -n "$gh_secret" ] && args+=(--bind
    "$gh_secret:GH_TOKEN,policy=$FACTORY_DIR/roles/github-worker.json,owner=${repo%%/*},repo=${repo#*/},push_owner=${push%%/*},push_repo=${push#*/}")
  [ -n "$ts_secret" ] && args+=(--bind "$ts_secret:TYPESAFE_API_KEY@api.typesafe.ai")
  [ -n "${FACTORY_HARNESS:-}" ] && args+=(-H "$FACTORY_HARNESS")
  [ -n "${FACTORY_POOL:-}" ] && args+=(--pool "$FACTORY_POOL")
  out=$("$DISCOBOX" "${args[@]}" "$repo" 2>&1) || { echo "$out" >&2; return 1; }
  # The id from the JSON it prints, or else by the run's own tag, which the
  # box carries from its creation.
  box=$(jq -r '.id // .sandbox.id // empty' <<<"$out" 2>/dev/null)
  [ -n "$box" ] || box=$("$DISCOBOX" ls -q --tag "feature.run_id=$id" 2>/dev/null | head -n 1)
  [ -n "$box" ] || { echo "discobox run made no box this run can find: $(head -c 300 <<<"$out")" >&2; return 1; }
  "$DISCOBOX" rename "$box" "$workflow ${repo#*/}#$num" >/dev/null 2>&1 || true
  printf '%s' "$box"
}

# box_rebind <box> <repo>: give an adopted box the secrets box_create binds
# at creation. The ones it had lapsed with the lead that delegated them.
box_rebind() {
  local b=$1 repo=$2 push
  local gh_secret=${FACTORY_GITHUB_SECRET-factory-github} ts_secret=${FACTORY_TYPESAFE_SECRET-factory-typesafe}
  push=$(push_repo "$repo")
  if [ -n "$gh_secret" ]; then
    "$DISCOBOX" secret bind "$gh_secret" "$b" --as GH_TOKEN --policy "$FACTORY_DIR/roles/github-worker.json" \
      --policy-arg "owner=${repo%%/*}" --policy-arg "repo=${repo#*/}" \
      --policy-arg "push_owner=${push%%/*}" --policy-arg "push_repo=${push#*/}" >/dev/null || return 1
  fi
  if [ -n "$ts_secret" ]; then
    "$DISCOBOX" secret bind "$ts_secret" "$b" --as TYPESAFE_API_KEY --route api.typesafe.ai >/dev/null || return 1
  fi
}

# box_find <repo> <number> <workflow>: the id of an existing (not archived)
# box for the issue and workflow, from an earlier run that failed and was
# kept. A box from the other workflow holds the wrong run, so it is not
# reused.
box_find() {
  "$DISCOBOX" ls -o json --tag feature.run --tag "feature.repo=$1" --tag "feature.issue=$2" \
    --tag "feature.workflow=${3:-feature}" 2>/dev/null \
    | jq -r 'first((.sandboxes // [])[] | select(.runtime.state != "archived") | .id) // empty'
}

box_start() { "$DISCOBOX" start "$1" >/dev/null; }
# box_list: "<box> <repo> <issue>" for each worker box that is not archived.
# `discobox ls` lists archived boxes too, until they are purged.
box_list() {
  "$DISCOBOX" ls -o json --tag feature.run \
    | jq -r '(.sandboxes // [])[] | select(.runtime.state != "archived") | "\(.id) \(.meta.tags["feature.repo"] // "-") \(.meta.tags["feature.issue"] // "-")"'
}
# box_led <box>: this lead leads the box. A box an earlier lead created was
# released when that lead went away, and must be adopted before use.
box_led() { "$DISCOBOX" ls -q --parent me 2>/dev/null | grep -qxF "$1"; }
# box_adopt <box> <reason>: ask a person to let this lead lead the box
# (console inbox, F4), and wait for the answer.
box_adopt() { "$DISCOBOX" adopt "$1" --reason "$2" >/dev/null; }
# box_skills <box>: copy the lead's worker skills over the box's. Skills
# are copied in at a box's first launch, so a reused box has the ones of
# the lead that created it.
box_skills() {
  tar -C "$FACTORY_DIR/worker-skills" -cf - . \
    | "$DISCOBOX" exec "$1" -- bash -c 'd="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills"; mkdir -p "$d" && tar -C "$d" -xf -'
}
# box_retire_reviews <box> <run-id>: move an earlier run's review rounds and
# check feedback aside, to previous/before-<run-id>/ in the run directory.
# A lane counts as done when its review file exists, so a reused box would
# otherwise re-judge the earlier run's reviews instead of writing new ones.
box_retire_reviews() {
  box_exec "$1" bash -c 'cd "$HOME/'"$RUN_HOME_DIR"'" 2>/dev/null || exit 0
    set -- design-review code-review feedback; old=()
    for d; do [ -e "$d" ] && old+=("$d"); done
    [ ${#old[@]} -eq 0 ] || { mkdir -p "previous/before-$0" && mv "${old[@]}" "previous/before-$0/"; }' "$2"
}
box_stop() { "$DISCOBOX" stop "$1" >/dev/null; }
# box_archive: `discobox rm` archives; a person can still bring it back.
box_archive() { "$DISCOBOX" rm "$1" >/dev/null; }
box_tag() { local b=$1; shift; "$DISCOBOX" tag "$b" "$@" >/dev/null; }
box_capture() { "$DISCOBOX" capture "$1" --trim --scrollback "${2:-40}" 2>&1; }
# box_dismiss: close a question the harness is showing (ASSUMED key name:
# the reference shows Enter and C-c; Escape is Claude Code's dismiss key).
box_dismiss() { "$DISCOBOX" send-key "$1" Escape >/dev/null; }

# box_exec <box> <command...>: run a command in the box's source directory.
box_exec() { local b=$1; shift; "$DISCOBOX" exec "$b" -- "$@"; }

# box_script <box> <script-file|-> [env...]: run a bash script in the box,
# streamed over stdin so nothing in the box can change it. KEY=VALUE
# arguments go into its environment.
box_script() {
  local b=$1 src=$2; shift 2
  if [ "$src" = - ]; then
    "$DISCOBOX" exec "$b" -- env "$@" bash -s
  else
    "$DISCOBOX" exec "$b" -- env "$@" bash -s <"$src"
  fi
}

# box_put <box> <relative-path-under-home>: write stdin to a file in the
# box, creating its directory.
box_put() {
  "$DISCOBOX" exec "$1" -- bash -c 'p="$HOME/$1"; mkdir -p "$(dirname "$p")" && cat >"$p"' _ "$2"
}

# box_send <box> <text>: type text into the harness and press Enter. Later
# waits count from this input.
box_send() {
  "$DISCOBOX" send "$1" "$2" >/dev/null && "$DISCOBOX" send-key "$1" Enter >/dev/null
}

# box_wait <box> <idle> [resume-point]: wait for the turn to end, a person
# to be needed, a StopFailure hook (a turn ended by an API error, usage
# limits among them), or the terminal to sit quiet for <idle>. Prints
# "<what held> <resume point>": finished, blocked[:kind], hook:StopFailure,
# idle. Exit 124 when nothing held within --for.
box_wait() {
  local b=$1 idle=$2 after=${3:-} limit=${4:-} out rc
  # No idle limit while a person is being asked something: a nudge would
  # type into their question. <limit> (a duration) ends the wait with exit
  # 124 when nothing held by then.
  out=$("$DISCOBOX" wait "$b" --until finished --until blocked --until StopFailure \
    ${idle:+--until "idle=$idle"} ${after:+--after "$after"} ${limit:+--for "$limit"} 2>&1)
  rc=$?
  [ "$rc" -eq 0 ] || { echo "$out" >&2; return "$rc"; }
  # "hook:StopFailure <hook-id> <resume>" has three fields; the others two.
  awk 'NF { held = $1; resume = $NF } END { print held, resume }' <<<"$out"
}

# ------------------------------------------------------------------ worker state

# wstate_get <box> <key>: a value from the worker's run.json.
wstate_get() {
  box_exec "$1" bash -c 'f="$HOME/'"$RUN_HOME_DIR"'/run.json"; [ -f "$f" ] && jq -r --arg k "$1" ".[\$k] // \"\" | tostring" "$f"' _ "$2" 2>/dev/null
}

# wstate_set <box> key=value...: merge values into the worker's run.json.
wstate_set() {
  local b=$1; shift
  box_exec "$b" bash -c '
    d="$HOME/'"$RUN_HOME_DIR"'"; f="$d/run.json"; mkdir -p "$d"; [ -f "$f" ] || echo "{}" >"$f"
    args=(); for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
    t=$(mktemp "$d/.run.json.XXXXXX") && jq "${args[@]}" ". + \$ARGS.named" "$f" >"$t" && mv "$t" "$f"' _ "$@"
}

# ------------------------------------------------------------------ checks

# run_check <box> <check> <phase> <attempt> <out> <err>: stream lib.sh and
# the check into the box and run it. Returns the check's exit code: 0 pass,
# 1 not yet, 75 infrastructure (and 124 when it timed out).
run_check() {
  local b=$1 check=$2 phase=$3 attempt=$4 out=$5 err=$6
  { cat "$FACTORY_DIR/checks/lib.sh"; echo; tail -n +2 "$FACTORY_DIR/checks/$check.sh"; } \
    | "$DISCOBOX" exec "$b" -- env \
        FEATURE_PHASE="$phase" FEATURE_ATTEMPT="$attempt" \
        FEATURE_REPRO_SHA256="${FEATURE_REPRO_SHA256:-}" FEATURE_ADR_SHA256="${FEATURE_ADR_SHA256:-}" \
        FEATURE_ADR_REVIEW="${FEATURE_ADR_REVIEW:-never}" \
        FEATURE_VERIFY_EACH_COMMIT="${FEATURE_VERIFY_EACH_COMMIT:-0}" FEATURE_VERIFY_TIMEOUT="${FEATURE_VERIFY_TIMEOUT:-1800}" \
        FEATURE_JUDGE="${FEATURE_JUDGE:-auto}" FEATURE_JEV_MODEL="${FEATURE_JEV_MODEL:-jev-1.14.0}" \
        FEATURE_JUDGE_ACCEPT="${FEATURE_JUDGE_ACCEPT:-0.8}" FEATURE_JUDGE_REJECT="${FEATURE_JUDGE_REJECT:-0.2}" \
        FEATURE_JUDGE_FALLBACK_MODEL="${FEATURE_JUDGE_FALLBACK_MODEL:-haiku}" \
        timeout "${FACTORY_CHECK_TIMEOUT:-21600}" bash -s >"$out" 2>"$err"
}

# ------------------------------------------------------------------ reviewer lanes

# run_lane <box> <reviewer-file> <attempt> <out>: one reviewer as a fresh,
# headless Claude Code session in the box, so it shares nothing with the
# author's session. Its JSON result goes to <out>.
run_lane() {
  local b=$1 reviewer=$2 attempt=$3 out=$4 name
  name=$(basename "$reviewer" .md)
  { cat "$reviewer"; printf '\n\nA (the attempt number) is %s.\n' "$attempt"; } \
    | box_put "$b" "$RUN_HOME_DIR/lanes/$name-$attempt.prompt" || return 1
  box_exec "$b" bash -lc '
    cd "$(jq -r ".[\"feature.work_dir\"] // empty" "$HOME/'"$RUN_HOME_DIR"'/run.json")" || exit 1
    timeout "$1" claude -p --output-format json --permission-mode bypassPermissions \
      ${2:+--model "$2"} <"$HOME/'"$RUN_HOME_DIR"'/lanes/$3-$4.prompt"' \
    _ "${FACTORY_LANE_TIMEOUT:-3600}" "${FACTORY_REVIEW_MODEL:-}" "$name" "$attempt" >"$out" 2>"$out.err"
}

# lane_done <box> <phase-dir> <attempt> <lane>: the lane's review exists.
lane_done() {
  box_exec "$1" bash -c 'test -s "$HOME/'"$RUN_HOME_DIR"'/$1/attempt-$2/$3.md"' _ "$2" "$3" "$4" 2>/dev/null
}

# ------------------------------------------------------------------ usage limits

# last_turn <box>: the main session's last assistant entry, as one TSV line:
# "<is-api-error> <timestamp> <text>". Claude Code keeps the transcript
# under its config dir's projects/; the newest .jsonl is the harness's
# session (the reviewer lanes and judges do not persist theirs).
last_turn() {
  box_script "$1" - <<'EOF'
f=$(ls -t "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/*.jsonl 2>/dev/null | head -n 1)
[ -n "$f" ] || { printf 'false\t-\t\n'; exit 0; }
jq -nr 'reduce (inputs | fromjson?) as $e (null; if $e.type == "assistant" then $e else . end)
  | [(.isApiErrorMessage == true), (.timestamp // "-"),
     ([.message.content[]? | select(.type == "text") | .text] | join(" "))] | @tsv' -R "$f" 2>/dev/null
EOF
}
