# shellcheck shell=bash
# poll_once: start runs for issues labelled "<prefix>:build".
#
# Ported from Gas City (my-city/assets/feature-from-issue/scripts/poll-labels.sh).
# Unchanged: labels carry the state, so it is visible on GitHub and survives
# restarts, and only an allowlisted user's label starts a run.
#
#   <p>:build      request a run          (you add it)
#   <p>:building   a run was started      (this poller)
#   <p>:done       run passed             (the driver's report)
#   <p>:needs-info run stopped at intake  (the driver's report)
#   <p>:failed     run failed, or it could not be started
#
# The issue's other labels pick the workflow: one that also carries the bug
# label (FEATURE_AUTO_BUG_LABEL, default "bug") runs the bugfix workflow;
# any other runs the feature workflow.
#
# An issue whose build label was last added by someone not on the allowlist
# is left alone: no run, no label change. The poll skips it every time
# until an allowlisted user adds the label again.
#
# What changed: repositories are listed directly (FEATURE_AUTO_REPOS, no
# rigs), and a launch records a new run for `serve` to drive instead of
# `gc sling`. The rehearsal (`gc sling --dry-run`) is now a preflight of the
# lead itself.
#
# Settings (factory.env): FEATURE_AUTO_REPOS, FEATURE_AUTO_ALLOW,
# FEATURE_AUTO_MAX_ACTIVE, FEATURE_AUTO_PR_MODE, FEATURE_AUTO_LABEL_PREFIX,
# FEATURE_AUTO_BUG_LABEL.

poll_once() {
  local PREFIX=${FEATURE_AUTO_LABEL_PREFIX:-db}
  local REPOS=${FEATURE_AUTO_REPOS:-}
  local ALLOW=${FEATURE_AUTO_ALLOW:-}
  local MAX_ACTIVE=${FEATURE_AUTO_MAX_ACTIVE:-3}
  local PR_MODE=${FEATURE_AUTO_PR_MODE:-ready}
  local BUG_LABEL=${FEATURE_AUTO_BUG_LABEL-bug}
  local MAX_LAUNCH_FAILURES=3
  local STATE="$FACTORY_STATE/poll"
  local L_BUILD="$PREFIX:build" L_BUILDING="$PREFIX:building" L_FAILED="$PREFIX:failed"
  # shellcheck disable=SC2034 # LOG_TAG is read by log() in lib/common.sh
  local LOG_FILE="$STATE/poll.log" LOG_TAG=poll
  local repo active=0 launched=0 n candidates num url workflow who out bug_json list_jq repos=()

  [[ "$PREFIX" =~ ^[A-Za-z0-9._-]+$ ]] || { log "error: FEATURE_AUTO_LABEL_PREFIX must match [A-Za-z0-9._-]+"; return 1; }
  [[ "$MAX_ACTIVE" =~ ^[0-9]+$ ]] || { log "error: FEATURE_AUTO_MAX_ACTIVE must be a number"; return 1; }
  case "$PR_MODE" in none|draft|ready) ;; *) log "error: FEATURE_AUTO_PR_MODE must be none, draft, or ready"; return 1 ;; esac
  mkdir -p "$STATE" || return 1
  trim_log "$LOG_FILE" 1000
  [ -n "$REPOS" ] || { log "FEATURE_AUTO_REPOS is empty; nothing to poll"; return 0; }
  [ -n "$ALLOW" ] || { log "FEATURE_AUTO_ALLOW is empty; nobody may trigger a run"; return 0; }
  command -v gh >/dev/null 2>&1 || { log "error: gh is not on PATH"; return 1; }

  # One poll at a time (serve's and a hand-run `factory poll`). mkdir is
  # atomic; a lock older than 10 minutes is left over from a killed poll.
  if ! mkdir "$STATE/running" 2>/dev/null; then
    if [ -n "$(find "$STATE/running" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
      rmdir "$STATE/running" 2>/dev/null; mkdir "$STATE/running" 2>/dev/null || return 0
    else
      log "another poll is running"; return 0
    fi
  fi
  # shellcheck disable=SC2064
  trap "rmdir '$STATE/running' 2>/dev/null; trap - RETURN" RETURN

  _allowed() { case ",${ALLOW// /}," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }
  _swap() { gh issue edit "$2" --repo "$1" --remove-label "$3" --add-label "$4" >/dev/null; }
  _labeller() {
    gh api "repos/$1/issues/$2/events" --paginate \
      --jq ".[] | select(.event == \"labeled\" and .label.name == \"$L_BUILD\") | .actor.login" \
      | tail -n 1
  }
  _failures_file() { printf '%s/failures-%s-%s' "$STATE" "${1//\//__}" "$2"; }
  _ensure_labels() {
    local repo=$1 have name color desc
    have=$(gh label list --repo "$repo" --limit 500 --json name --jq '.[].name') || return 1
    while IFS='|' read -r name color desc; do
      grep -qxF "$name" <<<"$have" && continue
      gh label create "$name" --repo "$repo" --color "$color" --description "$desc" >/dev/null || return 1
      log "$repo: created label $name"
    done <<EOF
$PREFIX:build|0E8A16|Ask the software factory to implement this issue
$PREFIX:building|FBCA04|The software factory is working on this issue
$PREFIX:done|1D76DB|The software factory finished this issue
$PREFIX:needs-info|D876E3|The software factory stopped at intake; see its comment
$PREFIX:failed|B60205|Software factory run failed or could not start
EOF
  }
  # _launch_failed <repo> <number> <current-label> <what> <output>
  _launch_failed() {
    local repo=$1 num=$2 current=$3 what=$4 out=$5 f count
    f=$(_failures_file "$repo" "$num")
    count=$(( $(cat "$f" 2>/dev/null || echo 0) + 1 ))
    echo "$count" >"$f"
    if [ "$count" -ge "$MAX_LAUNCH_FAILURES" ]; then
      _swap "$repo" "$num" "$current" "$L_FAILED"
      rm -f "$f"
      log "$repo#$num: $what failed $count times; marked $L_FAILED: $(tail -n 1 <<<"$out")"
    else
      [ "$current" = "$L_BUILD" ] || _swap "$repo" "$num" "$current" "$L_BUILD"
      log "$repo#$num: $what failed ($count of $MAX_LAUNCH_FAILURES); will retry: $(tail -n 1 <<<"$out")"
    fi
  }

  IFS=',' read -r -a repos <<<"${REPOS// /}"
  # Each candidate as "<number> <url> <workflow>". gh's --jq takes no
  # --arg, so the bug label goes in as a jq string literal; empty matches
  # nothing.
  bug_json=$(jq -n --arg l "$BUG_LABEL" '$l') || return 1
  # shellcheck disable=SC2016 # $bug is jq's variable, not the shell's
  list_jq="$bug_json as \$bug | sort_by(.number) | .[]"'
    | "\(.number) \(.url) \(if $bug != "" and any(.labels[]; .name == $bug) then "bugfix" else "feature" end)"'

  # Capacity: the building label is the count of runs in flight.
  for repo in "${repos[@]}"; do
    [ -n "$repo" ] || continue
    n=$(gh issue list --repo "$repo" --label "$L_BUILDING" --state open --limit 200 --json number --jq 'length') \
      || { log "error: $repo: cannot list $L_BUILDING issues"; return 1; }
    active=$((active + n))
  done

  for repo in "${repos[@]}"; do
    [ -n "$repo" ] || continue
    candidates=$(gh issue list --repo "$repo" --label "$L_BUILD" --state open --limit 50 \
      --json number,url,labels --jq "$list_jq") \
      || { log "error: $repo: cannot list $L_BUILD issues"; return 1; }
    [ -n "$candidates" ] || continue
    _ensure_labels "$repo" || { log "error: $repo: cannot create workflow labels"; return 1; }

    while read -r num url workflow <&3; do
      who=$(_labeller "$repo" "$num") || { log "$repo#$num: cannot read issue events; will retry"; continue; }
      if [ -z "$who" ] || ! _allowed "$who"; then
        log "$repo#$num: label added by '${who:-unknown}', who is not allowed; skipped"
        continue
      fi
      if [ "$active" -ge "$MAX_ACTIVE" ]; then
        log "$repo#$num: waiting; $active of $MAX_ACTIVE runs active"
        continue
      fi
      # Preflight first, so a broken lead fails here, before any label
      # changes, and the issue does not flap between build and building.
      if ! out=$(start_preflight 2>&1); then
        _launch_failed "$repo" "$num" "$L_BUILD" "preflight" "$out"
        continue
      fi
      # Claim before starting, so an overlapping poll cannot start it twice.
      _swap "$repo" "$num" "$L_BUILD" "$L_BUILDING" || { log "$repo#$num: cannot claim; will retry"; continue; }
      if out=$(start_run "$url" "$PR_MODE" "$workflow" 2>&1); then
        rm -f "$(_failures_file "$repo" "$num")"
        active=$((active + 1)); launched=$((launched + 1))
        log "$repo#$num: $workflow run started by $who: run $(tail -n 1 <<<"$out")"
      else
        _launch_failed "$repo" "$num" "$L_BUILDING" "start" "$out"
      fi
    done 3<<<"$candidates"
  done

  log "done: polled ${repos[*]}; $launched started, $active of $MAX_ACTIVE active"
}

# start_preflight: what `gc sling --dry-run` caught: the lead can create
# boxes and has everything a worker needs.
start_preflight() {
  [ -f "$FACTORY_DIR/worker-skills/feature-from-issue/SKILL.md" ] || { echo "worker skill missing"; return 1; }
  [ -f "$FACTORY_DIR/roles/github-worker.json" ] || { echo "roles/github-worker.json missing"; return 1; }
  "${DISCOBOX:-discobox}" ls -q >/dev/null 2>&1 || { echo "the discobox API refuses this box (was it started with --discobox-api?)"; return 1; }
}

# start_run <issue-url> <pr-mode> [feature|bugfix]: record a new run;
# `serve` drives it. Prints the run id.
start_run() {
  local url=$1 pr_mode=$2 workflow=${3:-feature} owner name num id existing
  [[ "$url" =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/issues/([0-9]+)$ ]] \
    || { echo "not a GitHub issue URL: $url" >&2; return 1; }
  owner=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} num=${BASH_REMATCH[3]}
  case "$pr_mode" in none|draft|ready) ;; *) echo "pr mode must be none, draft, or ready" >&2; return 1 ;; esac
  case "$workflow" in feature|bugfix) ;; *) echo "workflow must be feature or bugfix" >&2; return 1 ;; esac
  if existing=$(active_run_for "$owner/$name" "$num"); then
    echo "$owner/$name#$num is already running as $existing" >&2; return 1
  fi
  # A timestamp names the run; a second run within the same second gets a
  # suffix. mkdir without -p fails on an existing directory, so two starts
  # can never share one.
  local base n=1
  base="${owner}__${name}__${num}-$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$RUNS_DIR" || return 1
  id=$base
  until mkdir "$(run_dir "$id")" 2>/dev/null; do
    [ -e "$(run_dir "$id")" ] || return 1
    n=$((n + 1)); id="$base-$n"
  done
  rset "$id" "id=$id" "url=$url" "repo=$owner/$name" "issue=$num" "pr_mode=$pr_mode" "workflow=$workflow" \
    status=new phase=intake "created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)" || return 1
  printf '%s\n' "$id"
}
