# shellcheck shell=bash
# The run driver: what Gas City's formula engine did for feature-from-issue
# (my-city/formulas/feature-from-issue.toml), one worker box per run. A run
# follows one of two workflows, recorded in its state as `workflow`:
#
#   feature: intake -> gate -> workspace -> plan (+ ADR) -> design review
#            loop -> ADR review by a person (parked; revise <-> design
#            review until approved) -> implement (verified) -> code
#            review loop -> publish -> report (always)
#   bugfix:  intake -> gate -> workspace -> reproduce (the bug shows)
#            -> plan (root cause) -> design review loop
#            -> fix (verified, the bug no longer shows) -> code review loop
#            -> publish -> report (always)
#   conflict: resolve (rebase the PR the factory opened onto its base,
#            verified, pushed); the poll starts it when that PR conflicts
#   review:  address (a person's review of that PR, fixed and verified)
#            -> code review loop -> respond (pushed, each item answered on
#            the PR); the poll starts it on an allowlisted person's
#            feedback, in the issue's kept box when there is one
#
# Each phase is a turn of the worker's Claude session (typed in with
# `discobox send`, awaited with `discobox wait`), then a check script the
# lead streams into the box. A check failure spends an attempt and becomes
# the next attempt's feedback file, as gc.attempt_log did. Review phases run
# their reviewers as fresh headless sessions in the box, in parallel, then
# one turn of the worker's session revises or fixes, then the check judges
# the reviews. The first failing phase skips the rest (gc.on_fail =
# abort_scope), and report runs either way (the teardown step).
#
# Everything the driver needs to resume is in the run's state.json, so a
# restarted lead (or a killed driver) carries on where it stopped: a turn
# already typed in is awaited, not typed again; reviewer lanes whose review
# exists are not rerun.

# shellcheck source=box.sh
. "$FACTORY_DIR/lib/box.sh"
# shellcheck source=limits.sh
. "$FACTORY_DIR/lib/limits.sh"

# name kind max-attempts check
FEATURE_PHASES="
intake        agent  3 intake-recorded
gate          gate   1 gate-open
workspace     agent  2 workspace-ready
plan          agent  3 plan-ready
design-review review 4 design-review-approved
adr-review    human  1 -
implement     agent  3 verify-build
code-review   review 4 code-review-approved
publish       agent  2 publish-recorded
"
BUGFIX_PHASES="
intake        agent  3 intake-recorded
gate          gate   1 gate-open
workspace     agent  2 workspace-ready
reproduce     agent  3 repro-confirmed
plan          agent  3 bugfix-plan-ready
design-review review 4 bugfix-design-review-approved
fix           agent  3 verify-fix
code-review   review 4 bugfix-code-review-approved
publish       agent  2 publish-recorded
"
CONFLICT_PHASES="
resolve       agent  3 conflict-resolved
"
REVIEW_PHASES="
address       agent  3 review-addressed
code-review   review 4 code-review-approved
respond       agent  2 review-responded
"
# The ADR review's own worker phases, which run inside the adr-review
# phase rather than in order.
SUB_PHASES="
adr-publish   agent  2 adr-published
adr-revise    agent  3 adr-revised
"

# use_workflow <feature|bugfix>: pick the run's phases, worker skill and
# reviewers.
use_workflow() {
  WORKFLOW=$1
  case $WORKFLOW in
    feature) PHASE_TABLE=$FEATURE_PHASES SKILL=feature-from-issue ;;
    bugfix) PHASE_TABLE=$BUGFIX_PHASES SKILL=bugfix-from-issue ;;
    conflict) PHASE_TABLE=$CONFLICT_PHASES SKILL=feature-from-issue ;;
    review) PHASE_TABLE=$REVIEW_PHASES SKILL=feature-from-issue ;;
    *) return 1 ;;
  esac
}
use_workflow feature

phase_field() { awk -v p="$1" -v f="$2" '$1 == p { print $f }' <<<"$PHASE_TABLE$SUB_PHASES"; }
phase_names() { awk 'NF { print $1 }' <<<"$PHASE_TABLE"; }

# The review phases: their reviewers (reviewers/<name>.md, each writing
# <phase>/attempt-<A>/<lane>.md, where the lane is the name's last word),
# and the worker phase that revises or fixes after each round. The security
# reviewers serve both workflows.
review_lanes() {
  case $WORKFLOW:$1 in
    feature:design-review) echo "design-architecture design-testing design-security" ;;
    feature:code-review|review:code-review) echo "code-correctness code-design code-tests code-security" ;;
    bugfix:design-review) echo "bugfix-design-rootcause bugfix-design-testing design-security" ;;
    bugfix:code-review) echo "bugfix-code-correctness bugfix-code-scope bugfix-code-tests code-security" ;;
  esac
}
review_fix() { case $1 in design-review) echo design-revise ;; code-review) echo code-fix ;; esac; }

now() { printf '%s' "${FACTORY_NOW:-$(date +%s)}"; }
snooze() { ${FACTORY_SLEEP:-sleep} "$1"; }
# snooze_until <epoch>: sleep in chunks, so a long wait still logs and a
# changed clock is noticed.
snooze_until() {
  local left
  while left=$(( $1 - $(now) )); [ "$left" -gt 0 ]; do
    snooze $(( left < 600 ? left : 600 ))
    [ -n "${FACTORY_NOW:-}" ] && break   # tests: a fixed clock never moves
  done
}

fail_run() {
  rset "$RUN" outcome=fail "failed_phase=$1" "stop_reason=$2"
  log "run failed at $1: $2"
}

# ------------------------------------------------------------------ the box

# ensure_box: create the worker box, or reuse the box an earlier failed run
# of the same issue kept (as Gas City reused a kept workspace), and wait
# for its harness to come up.
ensure_box() {
  local repo num url pr_mode out bw=$WORKFLOW
  # A review run works in the box that built the PR, with its context.
  [ "$WORKFLOW" = review ] && bw=$(rget "$RUN" of | grep . || echo feature)
  BOX=$(rget "$RUN" box)
  if [ -z "$BOX" ]; then
    repo=$(rget "$RUN" repo) num=$(rget "$RUN" issue) url=$(rget "$RUN" url) pr_mode=$(rget "$RUN" pr_mode)
    BOX=$(box_find "$repo" "$num" "$bw")
    if [ -n "$BOX" ]; then
      log "reusing box $BOX from an earlier run of $repo#$num"
      if ! box_led "$BOX"; then
        log "box $BOX was kept by an earlier lead; asking a person to approve adopting it (console inbox, F4)"
        box_adopt "$BOX" "Software factory lead: resume the $bw run of $repo#$num in the box an earlier lead kept" \
          || { fail_run start "adopting kept box $BOX was refused or failed"; return 1; }
        box_rebind "$BOX" "$repo" || { fail_run start "cannot give adopted box $BOX its secrets"; return 1; }
        log "adopted box $BOX and bound its secrets"
      else
        # Bindings last only so long; one kept past that has lost them.
        box_rebind "$BOX" "$repo" || log "could not renew the secrets of $BOX; it keeps the ones it has"
      fi
      box_start "$BOX" || { fail_run start "cannot start kept box $BOX"; return 1; }
      box_retire_reviews "$BOX" "$RUN" || { fail_run start "cannot move the earlier run's reviews aside in $BOX"; return 1; }
      box_skills "$BOX" || log "could not refresh the worker skills in $BOX; it keeps the ones it has"
      box_tag "$BOX" "feature.run_id=$RUN" feature.phase=starting feature.status=running
    else
      out=$(box_create "$RUN" "$repo" "$num" "$url" "$pr_mode" "$bw" "$(rget "$RUN" adr_review | grep . || echo never)" 2>&1) \
        || { fail_run start "cannot create the worker box: $(tail -n 1 <<<"$out")"; return 1; }
      BOX=$out
      log "created box $BOX (discobox:///$BOX) for $url"
    fi
    rset "$RUN" "box=$BOX" status=running
    # The harness starts with no prompt; wait until it sits idle.
    box_wait "$BOX" 20s >/dev/null || log "the harness did not report ready; carrying on"
    if [ "${FACTORY_INSTALL_JJ:-1}" = 1 ] && [ "${FEATURE_VCS:-auto}" != git ]; then
      box_exec "$BOX" bash -lc 'command -v jj >/dev/null || brew install jj' >/dev/null 2>&1 \
        || log "could not install jj in $BOX; the run will use git"
    fi
  fi
  return 0
}

# ------------------------------------------------------------------ turns

# agent_turn: wait for the worker's turn to end. Handles what Gas City's
# wake order did: a usage limit (wait for the reset, then tell it to carry
# on), other API errors (back off and carry on), a quiet turn (nudge), and a
# question for a person (leave it to them, however long they take). Sets TURN_ERR
# and returns 1 when the turn cannot be finished.
agent_turn() {
  local after="" res rc held nudges=0 errors=0 transport=0 is_err ts text hit wake idle
  TURN_ERR=""
  while :; do
    idle=${FACTORY_TURN_IDLE:-30m}
    # While a question is on screen: no nudges and no time limit; it waits
    # for a person to answer it in the box.
    [ "$(rget "$RUN" status)" = needs-input ] && idle=""
    res=$(box_wait "$BOX" "$idle" "$after"); rc=$?
    if [ "$rc" -ne 0 ]; then
      transport=$((transport + 1))
      [ "$transport" -gt 10 ] && { TURN_ERR="cannot wait on box $BOX (exit $rc)"; return 1; }
      snooze 30; continue
    fi
    transport=0
    held=${res%% *} after=${res##* }
    case $held in
      finished|hook:StopFailure)
        IFS=$'\t' read -r is_err ts text < <(last_turn "$BOX")
        if [ "$is_err" = true ] && is_limit_text "$text"; then
          hit=$(iso_epoch "$ts") || hit=$(now)
          wake=$(limit_wake_epoch "$text" "$hit")
          rset "$RUN" status=limit "limit_until=$wake"
          box_tag "$BOX" feature.status=limit
          log "usage limit ($text); carrying on at $(date -u -d "@$wake" +%FT%TZ 2>/dev/null || date -u -r "$wake" +%FT%TZ)"
          snooze_until "$wake"
          rset "$RUN" status=running limit_until=
          box_tag "$BOX" feature.status=running
          box_send "$BOX" "Your usage limit has reset. Continue the phase you were working on from where you left off."
          after=""; continue
        fi
        if [ "$is_err" = true ]; then
          errors=$((errors + 1))
          [ "$errors" -gt 5 ] && { TURN_ERR="the worker's turns keep ending in API errors: $text"; return 1; }
          log "turn ended with an API error ($text); retrying in $((60 * errors))s"
          snooze $((60 * errors))
          box_send "$BOX" "The last turn ended with an API error. Continue the phase you were working on from where you left off."
          after=""; continue
        fi
        [ "$(rget "$RUN" status)" = running ] || { rset "$RUN" status=running; box_tag "$BOX" feature.status=running; }
        return 0 ;;
      blocked*)
        if [ "$(rget "$RUN" status)" != needs-input ]; then
          rset "$RUN" status=needs-input
          box_tag "$BOX" feature.status=needs-input
          log "the worker is waiting on a person ($held); answer it in the box: discobox attach $BOX"
          box_capture "$BOX" 20 | sed 's/^/  | /' >>"$LOG_FILE"
        fi
        continue ;;
      idle)
        nudges=$((nudges + 1))
        if [ "$nudges" -gt "${FACTORY_MAX_NUDGES:-6}" ]; then
          TURN_ERR="the worker stayed quiet without ending its turn after $((nudges - 1)) nudges"
          return 1
        fi
        log "the worker has been quiet for $idle without ending its turn; nudge $nudges"
        box_capture "$BOX" 20 | sed 's/^/  | /' >>"$LOG_FILE"
        box_send "$BOX" "You have been quiet for $idle without ending your turn. If you are waiting on something you started, check on it and carry on. When the phase is done, record its result and end your turn."
        after=""; continue ;;
      *)
        TURN_ERR="unexpected wait result: $res"; return 1 ;;
    esac
  done
}

# send_phase <phase> <attempt> <max> [extra]: type the phase in, once. The
# state remembers what was typed, so a restarted driver only waits.
send_phase() {
  local phase=$1 attempt=$2 max=$3 extra=${4:-} msg
  [ "$(rget "$RUN" sent)" = "$phase:$attempt" ] && return 0
  wstate_set "$BOX" "feature.step.$phase=" >/dev/null 2>&1
  msg="Use the $SKILL skill, phase \`$phase\` (attempt $attempt of $max)."
  [ "$attempt" -gt 1 ] && msg="$msg The check rejected the previous attempt: read \$HOME/feature-run/feedback/$phase-$((attempt - 1)).txt first."
  [ -n "$extra" ] && msg="$msg $extra"
  box_send "$BOX" "$msg" || return 1
  rset "$RUN" "sent=$phase:$attempt"
}

# ------------------------------------------------------------------ checks

# check_phase <phase> <check> <attempt>: run the check; 0 pass, 1 not yet,
# 75 could not run. CHECK_REASON holds its first complaint. A "not yet"
# leaves its stderr in the box as the next attempt's feedback file.
check_phase() {
  local phase=$1 check=$2 attempt=$3 rd out err rc tries=0
  rd=$(run_dir "$RUN"); out="$rd/check-$phase-$attempt.out"; err="$rd/check-$phase-$attempt.err"
  while :; do
    FEATURE_REPRO_SHA256=$(rget "$RUN" repro_sha256) FEATURE_ADR_SHA256=$(rget "$RUN" adr_sha256) \
      FEATURE_ADR_REVIEW=$(rget "$RUN" adr_review | grep . || echo never) \
      run_check "$BOX" "$check" "$phase" "$attempt" "$out" "$err"; rc=$?
    case $rc in
      0|1) break ;;
      124) echo "feature-check: the whole check ran past ${FACTORY_CHECK_TIMEOUT:-21600}s (FACTORY_CHECK_TIMEOUT); each verify run alone has FEATURE_VERIFY_TIMEOUT" >>"$err"; rc=1; break ;;
      *) tries=$((tries + 1))
         if [ "$tries" -gt 5 ]; then rc=75; break; fi
         log "check $check could not run (exit $rc); retrying"
         snooze 60 ;;
    esac
  done
  { sed "s/^/  $check: /" "$out"; sed "s/^/  $check: /" "$err"; } >>"$LOG_FILE" 2>/dev/null
  CHECK_REASON=$(grep -m 1 '^feature-check:' "$err" 2>/dev/null | sed 's/^feature-check: //')
  [ -n "$CHECK_REASON" ] || CHECK_REASON=$(tail -n 1 "$err" 2>/dev/null)
  if [ "$rc" -eq 1 ]; then
    box_put "$BOX" "feature-run/feedback/$phase-$attempt.txt" <"$err" \
      || log "could not write the feedback file for $phase attempt $attempt"
  fi
  return "$rc"
}

# ------------------------------------------------------------------ phases

# run_gate: Gas City's gate step, minus its lock (one box per issue).
run_gate() {
  local verdict
  verdict=$(wstate_get "$BOX" feature.intake.verdict)
  rset "$RUN" "intake_verdict=$verdict"
  check_phase gate gate-open 1 && return 0
  fail_run gate "$(wstate_get "$BOX" feature.stop_reason | grep . || echo "$CHECK_REASON")"
  return 1
}

# run_agent_phase <phase>: turns and checks until it passes or runs out.
run_agent_phase() {
  local phase=$1 max check attempt step rc
  max=$(phase_field "$phase" 3) check=$(phase_field "$phase" 4)
  attempt=$(rget "$RUN" "attempt.$phase"); attempt=${attempt:-1}
  while [ "$attempt" -le "$max" ]; do
    rset "$RUN" "attempt.$phase=$attempt"
    box_tag "$BOX" "feature.attempt=$attempt"
    send_phase "$phase" "$attempt" "$max" || { fail_run "$phase" "cannot type into box $BOX"; return 1; }
    agent_turn || { fail_run "$phase" "$TURN_ERR"; return 1; }
    step=$(wstate_get "$BOX" "feature.step.$phase")
    if [ "$step" = fail ]; then
      rset "$RUN" "needs_human=$(wstate_get "$BOX" feature.needs_human)"
      fail_run "$phase" "$(wstate_get "$BOX" feature.stop_reason | grep . || echo "$phase recorded a failure")"
      return 1
    fi
    check_phase "$phase" "$check" "$attempt"; rc=$?
    case $rc in
      0) rset "$RUN" sent=; log "$phase passed (attempt $attempt)"
         # The confirmed reproduction is frozen: the lead keeps its hash,
         # out of the worker's reach, for the fix gates.
         [ "$phase" = reproduce ] && rset "$RUN" "repro_sha256=$(wstate_get "$BOX" feature.repro.sha256)"
         return 0 ;;
      1) log "$phase: check failed (attempt $attempt of $max): $CHECK_REASON"
         attempt=$((attempt + 1)); rset "$RUN" sent= ;;
      *) fail_run "$phase" "the $check check could not run: $CHECK_REASON"; return 1 ;;
    esac
  done
  fail_run "$phase" "the $check check failed after $max attempts: $CHECK_REASON"
  return 1
}

# run_lanes <phase> <attempt>: every reviewer of the round, in parallel,
# each a fresh headless session. A lane stopped by a usage limit waits for
# the reset; one that fails otherwise is retried twice. Sets LANE_ERR.
run_lanes() {
  local phase=$1 attempt=$2 reviewer lane rd pids=() failed=()
  rd=$(run_dir "$RUN")
  for reviewer in $(review_lanes "$phase"); do
    lane=${reviewer##*-}
    (
      tries=0
      while :; do
        lane_done "$BOX" "$phase" "$attempt" "$lane" && exit 0
        out="$rd/lane-$phase-$attempt-$lane.json"
        run_lane "$BOX" "$FACTORY_DIR/reviewers/$reviewer.md" "$attempt" "$out"
        lane_done "$BOX" "$phase" "$attempt" "$lane" && exit 0
        text=$(jq -r '.result // empty' "$out" 2>/dev/null)
        if is_limit_text "$text"; then
          wake=$(limit_wake_epoch "$text" "$(now)")
          log "$phase lane $lane hit a usage limit ($text); retrying after the reset"
          snooze_until "$wake"
          continue
        fi
        tries=$((tries + 1))
        [ "$tries" -gt 2 ] && { log "$phase lane $lane failed: ${text:-$(tail -c 300 "$out.err" 2>/dev/null)}"; exit 1; }
        log "$phase lane $lane wrote no review; retrying"
        snooze 30
      done
    ) &
    pids+=("$!:$lane")
  done
  for p in "${pids[@]}"; do wait "${p%%:*}" || failed+=("${p#*:}"); done
  [ ${#failed[@]} -eq 0 ] && return 0
  LANE_ERR="reviewer lanes wrote no review: ${failed[*]}"
  return 1
}

# run_review_phase <phase>: rounds of reviews, fixes and the judging check.
# A second argument raises the last round allowed, for the rounds that
# follow an ADR revision.
run_review_phase() {
  local phase=$1 max check fix attempt rc
  max=${2:-$(phase_field "$phase" 3)} check=$(phase_field "$phase" 4) fix=$(review_fix "$phase")
  attempt=$(rget "$RUN" "attempt.$phase"); attempt=${attempt:-1}
  while [ "$attempt" -le "$max" ]; do
    rset "$RUN" "attempt.$phase=$attempt"
    box_tag "$BOX" "feature.attempt=$attempt"
    run_lanes "$phase" "$attempt" || { fail_run "$phase" "$LANE_ERR"; return 1; }
    log "$phase round $attempt: reviews written"
    # The fix turn uses the round's number, so it reads the right reviews.
    if [ "$(rget "$RUN" sent)" != "$fix:$attempt" ]; then
      wstate_set "$BOX" "feature.step.$fix=" >/dev/null 2>&1
      box_send "$BOX" "Use the $SKILL skill, phase \`$fix\` (attempt $attempt of $max). A = $attempt." \
        || { fail_run "$phase" "cannot type into box $BOX"; return 1; }
      rset "$RUN" "sent=$fix:$attempt"
    fi
    agent_turn || { fail_run "$phase" "$TURN_ERR"; return 1; }
    check_phase "$phase" "$check" "$attempt"; rc=$?
    case $rc in
      0) rset "$RUN" sent=; log "$phase passed (round $attempt)"; return 0 ;;
      1) log "$phase round $attempt: $CHECK_REASON"; attempt=$((attempt + 1)); rset "$RUN" sent= ;;
      *) fail_run "$phase" "the $check check could not run: $CHECK_REASON"; return 1 ;;
    esac
  done
  fail_run "$phase" "still blocked after $max rounds: $CHECK_REASON"
  return 1
}

# ------------------------------------------------------------------ ADR review

adr_label() { printf '%s:%s' "${FEATURE_AUTO_LABEL_PREFIX:-db}" "$1"; }

# park_for_review: hand the ADR to a person. The watermarks are the newest
# review and comment on the PR now, the worker's own replies included, so
# only what comes after counts as feedback. An approval label left from an
# earlier round is removed: the person approves the revision they see.
park_for_review() {
  local url repo pr seen_r seen_c
  url=$(rget "$RUN" pr_url) repo=$(rget "$RUN" repo); pr=${url##*/}
  if ! seen_r=$(gh api "repos/$repo/pulls/$pr/reviews" --paginate --jq '.[].id' | sort -n | tail -n 1) \
     || ! seen_c=$(gh api "repos/$repo/issues/$pr/comments" --paginate --jq '.[].id' | sort -n | tail -n 1); then
    fail_run adr-review "cannot read the reviews of $url"; return 1
  fi
  gh api -X DELETE "repos/$repo/issues/$pr/labels/$(adr_label adr-approved)" >/dev/null 2>&1
  # Give up the run's slot, unless this factory's poller did not start it.
  if gh issue view "$(rget "$RUN" url)" --json labels --jq '.labels[].name' 2>/dev/null | grep -qxF "$(adr_label building)"; then
    gh issue edit "$(rget "$RUN" url)" --remove-label "$(adr_label building)" --add-label "$(adr_label adr-review)" >/dev/null \
      || log "could not relabel the issue $(adr_label adr-review); it keeps its slot"
  fi
  rset "$RUN" status=parked adr_step=parked "adr_seen_review=${seen_r:-0}" "adr_seen_comment=${seen_c:-0}" \
    "parked_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  box_tag "$BOX" feature.status=adr-review
  box_stop "$BOX" || log "could not stop box $BOX"
  log "parked for ADR review: $url (the box is stopped; comment on the PR, or add $(adr_label adr-approved) to it)"
}

# adr_approved_before: the id of an earlier run of this issue in which a
# person approved this same ADR (the lead's own hash) in this same PR, with
# no feedback from an allowlisted user on the PR since. A relabel after a
# stop starts a new run, which must not ask for that approval again.
adr_approved_before() {
  local id found="" repo num sha url pr seen_r seen_c who
  repo=$(rget "$RUN" repo) num=$(rget "$RUN" issue) sha=$(rget "$RUN" adr_sha256) url=$(rget "$RUN" pr_url)
  { [ -n "$sha" ] && [ -n "$url" ]; } || return 1
  for id in $(run_ids); do
    [ "$id" != "$RUN" ] && [ "$(rget "$id" repo)" = "$repo" ] && [ "$(rget "$id" issue)" = "$num" ] \
      && [ "$(rget "$id" adr_step)" = approved ] && [ "$(rget "$id" adr_sha256)" = "$sha" ] \
      && [ "$(rget "$id" pr_url)" = "$url" ] && found=$id   # the newest wins
  done
  [ -n "$found" ] || return 1
  # Feedback after that approval: what the poll would have resumed on. A
  # person's approval came with none newer than the run's watermarks.
  pr=${url##*/}
  seen_r=$(rget "$found" adr_seen_review | grep . || echo 0) seen_c=$(rget "$found" adr_seen_comment | grep . || echo 0)
  who=$(gh api "repos/$repo/pulls/$pr/reviews" --paginate \
          --jq ".[] | select(.id > $seen_r and (.state == \"COMMENTED\" or .state == \"CHANGES_REQUESTED\")) | .user.login" \
        && gh api "repos/$repo/issues/$pr/comments" --paginate --jq ".[] | select(.id > $seen_c) | .user.login") || return 1
  while read -r who; do
    [ -n "$who" ] || continue
    case ",${FEATURE_AUTO_ALLOW// /}," in *",$who,"*) return 1 ;; esac
  done <<<"$who"
  printf '%s' "$found"
}

# adr_feedback <round>: the ADR's review feedback, in
# <run>/adr-review/round-<n>/.
adr_feedback() {
  pr_feedback "$RUN_HOME_DIR/adr-review/round-$1" "$(rget "$RUN" adr_new_reviews)" "$(rget "$RUN" adr_new_comments)" \
    && wstate_set "$BOX" "feature.adr.round=$1" >/dev/null
}

# pr_feedback <dir> <review-ids> <comment-ids>: write a person's reviews and
# comments on the run's PR into the box, as <dir>/feedback.md, and the ids
# that each need an answer as ids.txt. The lead fetches them, so the worker
# reads only what the poll accepted from allowlisted users.
pr_feedback() {
  local dir=$1 url repo pr rid cid md="" ids="" out
  url=$(rget "$RUN" pr_url) repo=$(rget "$RUN" repo); pr=${url##*/}
  for rid in $2; do
    out=$(gh api "repos/$repo/pulls/$pr/reviews/$rid" \
      --jq '"## Review \(.id) by \(.user.login) (\(.state))\n\n\(.body // "")\n"') || return 1
    md+="$out"$'\n'
    [ -n "$(gh api "repos/$repo/pulls/$pr/reviews/$rid" --jq '.body // ""')" ] && ids+="review $rid"$'\n'
    # shellcheck disable=SC2016 # the backticks are Markdown, inside jq
    out=$(gh api "repos/$repo/pulls/$pr/reviews/$rid/comments" --paginate \
      --jq '.[] | "### Comment \(.id) on \(.path):\(.line // .original_line // "?")\n\n```diff\n\(.diff_hunk // "")\n```\n\n\(.body)\n"') || return 1
    md+="$out"$'\n'
    ids+=$(gh api "repos/$repo/pulls/$pr/reviews/$rid/comments" --paginate --jq '.[] | "review-comment \(.id)"')$'\n'
  done
  for cid in $3; do
    out=$(gh api "repos/$repo/issues/comments/$cid" --jq '"## Comment \(.id) by \(.user.login)\n\n\(.body)\n"') || return 1
    md+="$out"$'\n'; ids+="comment $cid"$'\n'
  done
  printf '%s' "$md" | box_put "$BOX" "$dir/feedback.md" || return 1
  { grep . <<<"$ids" || true; } | box_put "$BOX" "$dir/ids.txt"
}

# run_adr_review: the person's review of the ADR. Publish it in a draft PR
# and park (exit 2). When the poll resumes the run: on feedback, revise the
# ADR, put it through the design reviewers again, republish, and park
# again; on approval, carry on. adr_step remembers where it got to.
run_adr_review() {
  local step start round prior
  while :; do
    step=$(rget "$RUN" adr_step)
    case $step in
      ""|publish)
        rset "$RUN" adr_step=publish
        run_agent_phase adr-publish || return 1
        rset "$RUN" "adr_sha256=$(wstate_get "$BOX" feature.adr.sha256)" "pr_url=$(wstate_get "$BOX" feature.pr_url)" \
          attempt.adr-publish= attempt.adr-revise=
        if prior=$(adr_approved_before); then
          rset "$RUN" adr_step=approved
          log "ADR unchanged since run $prior had it approved in $(rget "$RUN" pr_url), with no feedback since; implementing it"
          return 0
        fi
        park_for_review || return 1
        return 2 ;;
      parked)
        case $(rget "$RUN" adr_resume) in
          approved|revise)
            # A review can outlast the worker's secret bindings.
            box_rebind "$BOX" "$(rget "$RUN" repo)" || log "could not renew the secrets of $BOX; it keeps the ones it has"
            box_start "$BOX" || { fail_run adr-review "cannot start box $BOX"; return 1; }
            box_tag "$BOX" feature.status=running
            box_wait "$BOX" 20s >/dev/null || log "the harness did not report ready; carrying on" ;;
          *) log "parked, with no decision to resume on"; return 2 ;;
        esac
        if [ "$(rget "$RUN" adr_resume)" = approved ]; then
          rset "$RUN" adr_resume= adr_step=approved
          log "ADR approved; implementing it"
          return 0
        fi
        round=$(( $(rget "$RUN" adr_round | grep . || echo 0) + 1 ))
        adr_feedback "$round" || { fail_run adr-review "cannot fetch the review feedback"; return 1; }
        rset "$RUN" "adr_round=$round" adr_resume= adr_step=revise
        log "ADR review round $round: revising" ;;
      revise)
        run_agent_phase adr-revise || return 1
        # The revision goes through the design reviewers before the person
        # sees it, with a fresh budget of rounds.
        start=$(( $(rget "$RUN" attempt.design-review | grep . || echo 0) + 1 ))
        rset "$RUN" "attempt.design-review=$start" "adr_review_max=$((start + $(phase_field design-review 3) - 1))" adr_step=review ;;
      review)
        run_review_phase design-review "$(rget "$RUN" adr_review_max)" || return 1
        rset "$RUN" adr_step=publish ;;
      approved) return 0 ;;
      *) fail_run adr-review "unknown ADR review step '$step'"; return 1 ;;
    esac
  done
}

# ------------------------------------------------------------------ report

# label_result: swap <prefix>:building for the result label, only when this
# factory's poller started the run (a manual run's labels, and another
# factory's, such as Gas City's gc:building, are left alone).
label_result() {
  local url outcome verdict building result
  url=$(rget "$RUN" url) outcome=$(rget "$RUN" outcome) verdict=$(rget "$RUN" intake_verdict)
  building="${FEATURE_AUTO_LABEL_PREFIX:-db}:building"
  gh issue view "$url" --json labels --jq '.labels[].name' 2>/dev/null | grep -qxF "$building" || return 0
  if [ "$outcome" = pass ]; then result='done'
  elif [ -n "$(rget "$RUN" needs_human)" ]; then result=needs-info
  elif [ -n "$verdict" ] && [ "$verdict" != ready_to_build ]; then result=needs-info
  else result=failed
  fi
  if gh issue edit "$url" --remove-label "$building" --add-label "${building%:building}:$result" >/dev/null 2>&1; then
    log "labelled $url ${building%:building}:$result"
  else
    log "could not relabel $url; it still holds $building (one of the poller's slots)"
  fi
}

# report_run: the teardown. The worker writes the report and the issue
# comment; the lead relabels the issue and stops the box, which it keeps:
# until its PR is merged or closed on a pass with a PR, or for inspection
# otherwise (the poll archives it then). Either way no worker box is left
# running once its run is done: finished, failed, or waiting on
# a person, whose question is on the issue by then.
report_run() {
  local outcome pr_url msg
  outcome=$(rget "$RUN" outcome); outcome=${outcome:-pass}
  rset "$RUN" "outcome=$outcome" phase=report
  pr_url=$(rget "$RUN" pr_url)
  # Conflict and review runs tell the PR themselves; no report to write.
  if [ -n "$BOX" ] && [ "$WORKFLOW" != conflict ] && [ "$WORKFLOW" != review ]; then
    box_tag "$BOX" feature.phase=report
    if [ "$(rget "$RUN" sent)" != report:1 ]; then
      msg="Use the $SKILL skill, phase \`report\`. The run's outcome is $outcome."
      msg="$msg The build label is ${FEATURE_AUTO_LABEL_PREFIX:-db}:build."
      [ "$outcome" = fail ] && msg="$msg It failed in phase $(rget "$RUN" failed_phase): $(rget "$RUN" stop_reason)"
      [ -n "$(rget "$RUN" needs_human)" ] && msg="$msg It stopped because a person must decide something; ask it on the issue, as the report phase says: $(rget "$RUN" needs_human)"
      box_send "$BOX" "$msg" && rset "$RUN" sent=report:1
    fi
    FACTORY_MAX_NUDGES=2 agent_turn || log "report: $TURN_ERR"
    pr_url=$(wstate_get "$BOX" feature.pr_url)
    rset "$RUN" "pr_url=$pr_url"
  fi
  label_result
  # The review watch starts from the finished PR, past its ADR review. A
  # review run's PR was recorded as seen when the run started.
  if [ "$outcome" = pass ] && [ -n "$pr_url" ]; then
    case $WORKFLOW in feature|bugfix)
      review_seen "$(rget "$RUN" repo)" "${pr_url##*/}" || log "could not record the reviews seen on $pr_url; the poll starts from what it finds" ;;
    esac
  fi
  if [ -n "$BOX" ]; then
    if [ "$outcome" = pass ] && [ -n "$pr_url" ]; then
      box_tag "$BOX" feature.status=passed
      box_stop "$BOX" && log "stopped box $BOX and kept it until $pr_url is merged or closed"
    else
      if [ -n "$(rget "$RUN" needs_human)" ]; then box_tag "$BOX" feature.status=needs-human
      else box_tag "$BOX" "feature.status=$outcome"; fi
      box_stop "$BOX" && log "stopped box $BOX and kept it (discobox:///$BOX); relabel the issue to run it again"
    fi
  fi
  rset "$RUN" status=finished sent= "finished_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  log "run finished: $outcome${pr_url:+ ($pr_url)}"
}

# ------------------------------------------------------------------ main

# pr_ready: a conflict or review run's worker reads its PR from run.json;
# a review run's feedback goes in <run>/pr-review/<run-id>/.
pr_ready() {
  case $WORKFLOW in conflict|review) ;; *) return 0 ;; esac
  [ -n "$(rget "$RUN" pr_url)" ] || { fail_run start "a $WORKFLOW run needs its pull request (pr_url)"; return 1; }
  wstate_set "$BOX" "feature.pr_url=$(rget "$RUN" pr_url)" || { fail_run start "cannot record the pull request in $BOX"; return 1; }
  [ "$WORKFLOW" = review ] || return 0
  [ "$(rget "$RUN" phase)" = address ] || return 0   # written once, before the first phase
  if ! pr_feedback "$RUN_HOME_DIR/pr-review/$RUN" "$(rget "$RUN" review_new_reviews)" "$(rget "$RUN" review_new_comments)" \
     || ! wstate_set "$BOX" "feature.review.run=$RUN" >/dev/null; then
    fail_run start "cannot fetch the review feedback"; return 1
  fi
}

# drive <run-id>: drive one run to the end. Safe to run again after a stop.
drive() {
  local phase started=0 kind rc
  RUN=$1
  [ -d "$(run_dir "$RUN")" ] || die "no run $RUN"
  # shellcheck disable=SC2034 # LOG_TAG is read by log() in lib/common.sh
  LOG_FILE="$(run_dir "$RUN")/drive.log" LOG_TAG="drive $RUN"
  [ "$(rget "$RUN" status)" = finished ] && { log "already finished"; return 0; }
  [ "$(rget "$RUN" status)" = parked ] && { log "parked for ADR review; the poll resumes it"; return 0; }
  use_workflow "$(rget "$RUN" workflow | grep . || echo feature)" || die "run $RUN has an unknown workflow '$(rget "$RUN" workflow)'"
  BOX=""
  if [ -z "$(rget "$RUN" outcome)" ] && ensure_box && pr_ready; then
    for phase in $(phase_names); do
      # Resume: skip the phases before the recorded one.
      [ "$started" = 1 ] || [ "$phase" = "$(rget "$RUN" phase)" ] || [ -z "$(rget "$RUN" phase)" ] || continue
      started=1
      rset "$RUN" "phase=$phase"
      box_tag "$BOX" "feature.phase=$phase"
      kind=$(phase_field "$phase" 2)
      if [ "$phase" = publish ] && [ "$(rget "$RUN" pr_mode)" = none ]; then
        log "publish skipped: pr_mode none"; continue
      fi
      if [ "$kind" = human ] && [ "$(rget "$RUN" adr_review)" != always ]; then
        log "$phase skipped: ADR review is off for this run"; continue
      fi
      case $kind in
        human) run_adr_review; rc=$?
               [ "$rc" = 2 ] && return 0   # parked: no report until it ends
               [ "$rc" = 0 ] || break ;;
        gate) run_gate || break ;;
        agent) run_agent_phase "$phase" || break ;;
        review) run_review_phase "$phase" || break ;;
      esac
      [ "$phase" = intake ] && rset "$RUN" "intake_verdict=$(wstate_get "$BOX" feature.intake.verdict)"
    done
  fi
  BOX=${BOX:-$(rget "$RUN" box)}
  report_run
}
