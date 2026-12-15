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
#   <p>:adr-review a feature run is parked until a person reviews its ADR
#                  (the driver); it holds no run slot while it waits
#   <p>:adr-approved  on the run's pull request: the ADR is approved (you)
#
# A parked run resumes, when a slot is free, once an allowlisted user
# reviews the draft PR that holds the ADR: a submitted review or a comment
# on the PR (newer than the run parked) sends it back to revise the ADR; an
# approving review, or the adr-approved label on the PR, sends it on to
# implement. A closed PR or issue ends the run as failed.
#
# Each poll also archives the worker boxes no run is using whose issue is
# closed or whose PR is merged or closed. A box an earlier lead kept must be adopted first, which waits for
# a person (console inbox, F4); that happens in the background.
#
# Each poll also watches the pull requests of issues the factory finished
# (<p>:done, still open): one that conflicts with its base branch starts a
# conflict run, which rebases it onto the base, verifies and pushes. It holds a
# run slot and the building label while it works. It is tried once per
# commit of the base branch (poll/conflict-<repo>-<pr> holds the last one
# tried), so a run that cannot resolve it waits for the base to move.
#
# Each poll also watches those pull requests for a person's review: a
# submitted review, an inline comment or a PR comment from an allowlisted
# user, newer than poll/review-<repo>-<pr> (the newest review and comment
# ids already seen), starts a review run in the issue's kept box. It
# addresses the items, has them code reviewed, pushes, and answers each
# on the PR. The worker ends what it posts with <!-- software-factory -->,
# and those are never feedback, so a factory that uses its owner's account
# does not answer itself. A PR first seen with no ids file starts from
# what is there; the run that opened it records them when it finishes.
#
# The issue's other labels pick the workflow: one that also carries the bug
# label (FEATURE_AUTO_BUG_LABEL, default "bug") runs the bugfix workflow;
# any other runs the feature workflow. A feature issue that also carries
# <prefix>:skip-adr, added by an allowlisted user, runs without an ADR
# review.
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
  local L_BUILD="$PREFIX:build" L_BUILDING="$PREFIX:building" L_FAILED="$PREFIX:failed" L_DONE="$PREFIX:done"
  local L_ADR_REVIEW="$PREFIX:adr-review" L_ADR_APPROVED="$PREFIX:adr-approved" L_SKIP_ADR="$PREFIX:skip-adr"
  # shellcheck disable=SC2034 # LOG_TAG is read by log() in lib/common.sh
  local LOG_FILE="$STATE/poll.log" LOG_TAG=poll
  local repo active=0 launched=0 resumed=0 n candidates num url workflow skip adr skipper who out bug_json skip_json list_jq existing right repos=()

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
  # _labeller <repo> <number> [label]: who last added the label (default:
  # the build label) to the issue or pull request.
  _labeller() {
    gh api "repos/$1/issues/$2/events" --paginate \
      --jq ".[] | select(.event == \"labeled\" and .label.name == \"${3:-$L_BUILD}\") | .actor.login" \
      | tail -n 1
  }
  _has_label() { gh api "repos/$1/issues/$2/labels" --jq '.[].name' 2>/dev/null | grep -qxF "$3"; }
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
$PREFIX:adr-review|C5DEF5|The software factory is waiting for a person to review the ADR in its draft PR
$PREFIX:skip-adr|BFDADC|Build this feature without an ADR review
$PREFIX:adr-approved|0E8A16|On the draft PR: the ADR is approved; the software factory implements it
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

  # _resume_parked: the runs parked for ADR review that a person has
  # answered, in order, while slots are free. Only allowlisted users'
  # reviews, comments and labels count, so nobody else can steer a run.
  _resume_parked() {
    local id repo num url pr st ist reviews comments rid cid who state approved decision new_r new_c
    for id in $(run_ids); do
      [ "$(rget "$id" status)" = parked ] || continue
      repo=$(rget "$id" repo) num=$(rget "$id" issue) url=$(rget "$id" pr_url); pr=${url##*/}
      if ! st=$(gh api "repos/$repo/pulls/$pr" --jq .state 2>/dev/null) \
         || ! ist=$(gh api "repos/$repo/issues/$num" --jq .state 2>/dev/null); then
        log "$repo#$num: cannot read $url or its issue; will retry"; continue
      fi
      if [ "$st" != open ] || [ "$ist" != open ]; then
        _has_label "$repo" "$num" "$L_ADR_REVIEW" && _swap "$repo" "$num" "$L_ADR_REVIEW" "$L_FAILED"
        rset "$id" outcome=fail failed_phase=adr-review status=finished \
          "stop_reason=the ADR's pull request or its issue was closed during review" \
          "finished_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        log "$repo#$num: closed during ADR review; run $id ended as failed"
        continue
      fi
      if ! reviews=$(gh api "repos/$repo/pulls/$pr/reviews" --paginate --jq '.[] | "\(.id) \(.user.login) \(.state)"') \
         || ! comments=$(gh api "repos/$repo/issues/$pr/comments" --paginate --jq '.[] | "\(.id) \(.user.login)"'); then
        log "$repo#$num: cannot read the reviews of $url; will retry"; continue
      fi
      new_r="" new_c="" approved=""
      while read -r rid who state; do
        if [ -z "$rid" ] || [ "$rid" -le "$(rget "$id" adr_seen_review | grep . || echo 0)" ] || ! _allowed "$who"; then
          continue
        fi
        case $state in
          APPROVED) approved="an approving review by $who" ;;
          COMMENTED|CHANGES_REQUESTED) new_r+=" $rid" ;;
        esac
      done <<<"$reviews"
      while read -r cid who; do
        [ -n "$cid" ] && [ "$cid" -gt "$(rget "$id" adr_seen_comment | grep . || echo 0)" ] && _allowed "$who" && new_c+=" $cid"
      done <<<"$comments"
      if [ -z "$approved" ] && _has_label "$repo" "$pr" "$L_ADR_APPROVED"; then
        who=$(_labeller "$repo" "$pr" "$L_ADR_APPROVED")
        if [ -n "$who" ] && _allowed "$who"; then approved="$L_ADR_APPROVED from $who"
        else log "$repo#$num: $L_ADR_APPROVED was added by '${who:-unknown}', who is not allowed; ignored"; fi
      fi
      # Feedback wins over approval: the person sees the revision first.
      new_r=${new_r# } new_c=${new_c# }
      if [ -n "$new_r$new_c" ]; then decision=revise
      elif [ -n "$approved" ]; then decision=approved
      else continue
      fi
      if [ "$active" -ge "$MAX_ACTIVE" ]; then
        log "$repo#$num: ADR $decision; waiting for a slot ($active of $MAX_ACTIVE runs active)"
        continue
      fi
      # Record the decision, then take the slot back; undo the record if
      # the label cannot move, so the next poll tries again.
      rset "$id" status=running "adr_resume=$decision" "adr_new_reviews=$new_r" "adr_new_comments=$new_c" \
        || { log "$repo#$num: cannot record the ADR decision for run $id; will retry"; continue; }
      if _has_label "$repo" "$num" "$L_ADR_REVIEW" && ! _swap "$repo" "$num" "$L_ADR_REVIEW" "$L_BUILDING"; then
        rset "$id" status=parked adr_resume= adr_new_reviews= adr_new_comments=
        log "$repo#$num: cannot claim; will retry"; continue
      fi
      active=$((active + 1)); resumed=$((resumed + 1))
      if [ "$decision" = approved ]; then log "$repo#$num: ADR approved ($approved); resuming run $id"
      else log "$repo#$num: ADR feedback (reviews: ${new_r:-none}; comments: ${new_c:-none}); resuming run $id to revise"; fi
    done
  }

  # _pr_of <repo> <number>: the PR of the issue's newest run that recorded one.
  _pr_of() {
    local id url=""
    for id in $(run_ids); do
      [ "$(rget "$id" repo)" = "$1" ] && [ "$(rget "$id" issue)" = "$2" ] && [ -n "$(rget "$id" pr_url)" ] \
        && url=$(rget "$id" pr_url)
    done
    printf '%s' "$url"
  }
  # _sweep_closed: archive a box once no run uses it and its issue is
  # closed or its PR merged or closed. Adopting a box kept by an earlier lead waits for a person, so it
  # runs in the background; adopt-<box> holds its pid, or "denied".
  _sweep_closed() {
    local boxes box repo num st f pid url why
    boxes=$(box_list) || { log "cannot list the worker boxes; will retry"; return 0; }
    while read -r box repo num; do
      { [ -n "$box" ] && [ "$repo" != - ] && [ "$num" != - ]; } || continue
      active_run_for "$repo" "$num" >/dev/null && continue
      st=$(gh api "repos/$repo/issues/$num" --jq .state 2>/dev/null) \
        || { log "$repo#$num: cannot read the issue of box $box; will retry"; continue; }
      why="issue closed"
      if [ "$st" != closed ]; then
        url=$(_pr_of "$repo" "$num"); [ -n "$url" ] || continue
        # A merged PR is closed too.
        st=$(gh api "repos/$repo/pulls/${url##*/}" --jq .state 2>/dev/null) \
          || { log "$repo#$num: cannot read $url of box $box; will retry"; continue; }
        [ "$st" = closed ] || continue
        why="$url merged or closed"
      fi
      if box_led "$box"; then
        if box_archive "$box"; then log "$repo#$num: $why; archived box $box"
        else log "$repo#$num: $why; cannot archive box $box; will retry"; fi
        continue
      fi
      f="$STATE/adopt-$box"
      pid=$(cat "$f" 2>/dev/null)
      [ "$pid" = denied ] && continue
      [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && continue
      log "$repo#$num: $why; box $box was kept by an earlier lead; asking a person to approve adopting it to archive it (console inbox, F4)"
      (
        if ! box_adopt "$box" "Software factory lead: archive the box of $repo#$num, whose issue is closed"; then
          echo denied >"$f"; log "$repo#$num: adopting box $box was refused or failed; it is kept (remove $f to ask again)"
        elif box_archive "$box"; then rm -f "$f"; log "$repo#$num: adopted and archived box $box"
        else rm -f "$f"; log "$repo#$num: adopted box $box but cannot archive it; will retry"
        fi
      ) </dev/null >/dev/null 2>&1 &
      echo "$!" >"$f"
    done <<<"$boxes"
  }

  # _resolve_conflicts: a conflict run for each finished issue whose pull
  # request conflicts with its base, once per base commit.
  _resolve_conflicts() {
    local repo issues num url pr_url pr st mergeable base sha f out
    for repo in "${repos[@]}"; do
      [ -n "$repo" ] || continue
      issues=$(gh issue list --repo "$repo" --label "$L_DONE" --state open --limit 100 --json number,url \
        --jq '.[] | "\(.number) \(.url)"') || { log "$repo: cannot list $L_DONE issues; will retry"; continue; }
      while read -r num url; do
        [ -n "$num" ] || continue
        active_run_for "$repo" "$num" >/dev/null && continue
        pr_url=$(_pr_of "$repo" "$num")
        [ -n "$pr_url" ] || continue
        pr=${pr_url##*/}
        # mergeable is null while GitHub works it out: the next poll sees it.
        read -r st mergeable base < <(gh api "repos/$repo/pulls/$pr" --jq '"\(.state) \(.mergeable) \(.base.ref)"' 2>/dev/null)
        [ "${st:-}" = open ] && [ "${mergeable:-}" = false ] || continue
        sha=$(gh api "repos/$repo/branches/$base" --jq .commit.sha 2>/dev/null) && [ -n "$sha" ] \
          || { log "$repo#$num: cannot read $base's tip; will retry"; continue; }
        f="$STATE/conflict-${repo//\//__}-$pr"
        [ "$(cat "$f" 2>/dev/null)" = "$sha" ] && continue
        if [ "$active" -ge "$MAX_ACTIVE" ]; then
          log "$repo#$num: $pr_url conflicts with $base; waiting for a slot ($active of $MAX_ACTIVE runs active)"; continue
        fi
        out=$(start_preflight 2>&1) || { log "$repo#$num: preflight failed; will retry: $out"; continue; }
        _swap "$repo" "$num" "$L_DONE" "$L_BUILDING" || { log "$repo#$num: cannot claim; will retry"; continue; }
        if out=$(start_run "$url" "$PR_MODE" conflict "" "$pr_url" 2>&1); then
          echo "$sha" >"$f"
          active=$((active + 1)); launched=$((launched + 1))
          log "$repo#$num: $pr_url conflicts with $base (${sha:0:12}); conflict run $(tail -n 1 <<<"$out") started"
        else
          _swap "$repo" "$num" "$L_BUILDING" "$L_DONE"
          log "$repo#$num: cannot start a conflict run; will retry: $(tail -n 1 <<<"$out")"
        fi
      done <<<"$issues"
    done
  }

  # _address_reviews: a review run for each finished issue whose open pull
  # request has an allowlisted person's feedback since it was last seen.
  # shellcheck disable=SC2016 # $bug and $m are jq's variables, not the shell's
  _address_reviews() {
    local repo issues num url of pr_url pr st f seen_r seen_c rs cs out id
    local mine='"<!-- software-factory -->" as $m'
    for repo in "${repos[@]}"; do
      [ -n "$repo" ] || continue
      issues=$(gh issue list --repo "$repo" --label "$L_DONE" --state open --limit 100 --json number,url,labels \
        --jq "$bug_json"' as $bug | .[] | "\(.number) \(.url) \(if $bug != "" and any(.labels[]; .name == $bug) then "bugfix" else "feature" end)"') \
        || { log "$repo: cannot list $L_DONE issues; will retry"; continue; }
      while read -r num url of; do
        [ -n "$num" ] || continue
        active_run_for "$repo" "$num" >/dev/null && continue
        pr_url=$(_pr_of "$repo" "$num"); [ -n "$pr_url" ] || continue
        pr=${pr_url##*/}
        st=$(gh api "repos/$repo/pulls/$pr" --jq .state 2>/dev/null) && [ "$st" = open ] || continue
        f="$STATE/review-${repo//\//__}-$pr"
        if ! read -r seen_r seen_c <"$f" 2>/dev/null; then
          review_seen "$repo" "$pr" && log "$repo#$num: watching $pr_url for reviews from here on"
          continue
        fi
        # Reviews with a body, or an inline comment, and PR comments: newer,
        # from an allowlisted user, and not the worker's own.
        if ! rs=$( { gh api "repos/$repo/pulls/$pr/reviews" --paginate \
                       --jq "$mine"' | .[] | select((.body // "") != "" and ((.body // "") | contains($m) | not)) | "\(.id) \(.user.login)"' \
                     && gh api "repos/$repo/pulls/$pr/comments" --paginate \
                       --jq "$mine"' | .[] | select(.body | contains($m) | not) | "\(.pull_request_review_id) \(.user.login)"'; } ) \
           || ! cs=$(gh api "repos/$repo/issues/$pr/comments" --paginate \
                       --jq "$mine"' | .[] | select(.body | contains($m) | not) | "\(.id) \(.user.login)"'); then
          log "$repo#$num: cannot read the reviews of $pr_url; will retry"; continue
        fi
        rs=$(while read -r id who; do [ -n "$id" ] && [ "$id" -gt "$seen_r" ] && _allowed "$who" && echo "$id"; done <<<"$rs" | sort -nu | tr '\n' ' ')
        cs=$(while read -r id who; do [ -n "$id" ] && [ "$id" -gt "$seen_c" ] && _allowed "$who" && echo "$id"; done <<<"$cs" | sort -nu | tr '\n' ' ')
        { [ -n "${rs// /}" ] || [ -n "${cs// /}" ]; } || continue
        if [ "$active" -ge "$MAX_ACTIVE" ]; then
          log "$repo#$num: $pr_url has a review to address; waiting for a slot ($active of $MAX_ACTIVE runs active)"; continue
        fi
        out=$(start_preflight 2>&1) || { log "$repo#$num: preflight failed; will retry: $out"; continue; }
        _swap "$repo" "$num" "$L_DONE" "$L_BUILDING" || { log "$repo#$num: cannot claim; will retry"; continue; }
        if out=$(start_run "$url" "$PR_MODE" review "" "$pr_url" 2>&1) && id=$(tail -n 1 <<<"$out") \
           && rset "$id" "of=$of" "review_new_reviews=${rs% }" "review_new_comments=${cs% }"; then
          # Seen up to what the run addresses; anything newer starts the next run.
          echo "$(tr ' ' '\n' <<<"$seen_r $rs" | grep . | sort -n | tail -n 1) $(tr ' ' '\n' <<<"$seen_c $cs" | grep . | sort -n | tail -n 1)" >"$f"
          active=$((active + 1)); launched=$((launched + 1))
          log "$repo#$num: $pr_url has a review to address (reviews: ${rs:-none}, comments: ${cs:-none}); review run $id started"
        else
          _swap "$repo" "$num" "$L_BUILDING" "$L_DONE"
          log "$repo#$num: cannot start a review run; will retry: $(tail -n 1 <<<"$out")"
        fi
      done <<<"$issues"
    done
  }

  IFS=',' read -r -a repos <<<"${REPOS// /}"
  # Each candidate as "<number> <url> <workflow> <skip-adr|->". gh's --jq
  # takes no --arg, so the labels go in as jq string literals; an empty bug
  # label matches nothing.
  bug_json=$(jq -n --arg l "$BUG_LABEL" '$l') || return 1
  skip_json=$(jq -n --arg l "$L_SKIP_ADR" '$l') || return 1
  # shellcheck disable=SC2016 # $bug and $skip are jq's variables, not the shell's
  list_jq="$bug_json as \$bug | $skip_json as \$skip | sort_by(.number) | .[]"'
    | "\(.number) \(.url) \(if $bug != "" and any(.labels[]; .name == $bug) then "bugfix" else "feature" end) \(if any(.labels[]; .name == $skip) then "skip-adr" else "-" end)"'

  # Capacity: the building label is the count of runs in flight.
  for repo in "${repos[@]}"; do
    [ -n "$repo" ] || continue
    n=$(gh issue list --repo "$repo" --label "$L_BUILDING" --state open --limit 200 --json number --jq 'length') \
      || { log "error: $repo: cannot list $L_BUILDING issues"; return 1; }
    active=$((active + n))
  done

  # Parked runs first: they are older than any new issue.
  _resume_parked
  # After it: a parked run whose issue closed has just finished.
  _sweep_closed
  # Finished work before new work, as with parked runs.
  _resolve_conflicts
  _address_reviews

  for repo in "${repos[@]}"; do
    [ -n "$repo" ] || continue
    candidates=$(gh issue list --repo "$repo" --label "$L_BUILD" --state open --limit 50 \
      --json number,url,labels --jq "$list_jq") \
      || { log "error: $repo: cannot list $L_BUILD issues"; return 1; }
    [ -n "$candidates" ] || continue
    _ensure_labels "$repo" || { log "error: $repo: cannot create workflow labels"; return 1; }

    while read -r num url workflow skip <&3; do
      who=$(_labeller "$repo" "$num") || { log "$repo#$num: cannot read issue events; will retry"; continue; }
      if [ -z "$who" ] || ! _allowed "$who"; then
        log "$repo#$num: label added by '${who:-unknown}', who is not allowed; skipped"
        continue
      fi
      # The build label on an issue that still has a run (a person moved
      # it by hand): no new run, and no failure. Put back the label that
      # says where the run is.
      if existing=$(active_run_for "$repo" "$num"); then
        if [ "$(rget "$existing" status)" = parked ]; then right=$L_ADR_REVIEW; else right=$L_BUILDING; fi
        if _swap "$repo" "$num" "$L_BUILD" "$right"; then
          [ "$right" = "$L_BUILDING" ] && active=$((active + 1))
          log "$repo#$num: run $existing is still $(rget "$existing" status); put back $right instead of starting another"
        else log "$repo#$num: run $existing is still $(rget "$existing" status); cannot relabel; will retry"; fi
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
      # The skip label skips a person's review, so it counts only from an
      # allowlisted user, like the build label.
      adr=""
      if [ "$skip" = skip-adr ] && [ "$workflow" = feature ]; then
        skipper=$(_labeller "$repo" "$num" "$L_SKIP_ADR") || { log "$repo#$num: cannot read issue events; will retry"; continue; }
        if [ -n "$skipper" ] && _allowed "$skipper"; then adr=never
        else log "$repo#$num: $L_SKIP_ADR was added by '${skipper:-unknown}', who is not allowed; the ADR will be reviewed"; fi
      fi
      # Claim before starting, so an overlapping poll cannot start it twice.
      _swap "$repo" "$num" "$L_BUILD" "$L_BUILDING" || { log "$repo#$num: cannot claim; will retry"; continue; }
      if out=$(start_run "$url" "$PR_MODE" "$workflow" "$adr" 2>&1); then
        rm -f "$(_failures_file "$repo" "$num")"
        active=$((active + 1)); launched=$((launched + 1))
        log "$repo#$num: $workflow run started by $who: run $(tail -n 1 <<<"$out")"
      else
        _launch_failed "$repo" "$num" "$L_BUILDING" "start" "$out"
      fi
    done 3<<<"$candidates"
  done

  log "done: polled ${repos[*]}; $launched started, $resumed resumed, $active of $MAX_ACTIVE active"
}

# start_preflight: what `gc sling --dry-run` caught: the lead can create
# boxes and has everything a worker needs.
start_preflight() {
  [ -f "$FACTORY_DIR/worker-skills/feature-from-issue/SKILL.md" ] || { echo "worker skill missing"; return 1; }
  [ -f "$FACTORY_DIR/roles/github-worker.json" ] || { echo "roles/github-worker.json missing"; return 1; }
  "${DISCOBOX:-discobox}" ls -q >/dev/null 2>&1 || { echo "the discobox API refuses this box (was it started with --discobox-api?)"; return 1; }
}

# start_run <issue-url> <pr-mode> [feature|bugfix|conflict] [adr-review]
# [pr-url]: record a new run; `serve` drives it. adr-review (always or
# never) overrides FEATURE_ADR_REVIEW. A conflict run needs the PR it
# resolves. Prints the run id.
start_run() {
  local url=$1 pr_mode=$2 workflow=${3:-feature} owner name num id existing
  [[ "$url" =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/issues/([0-9]+)$ ]] \
    || { echo "not a GitHub issue URL: $url" >&2; return 1; }
  owner=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} num=${BASH_REMATCH[3]}
  case "$pr_mode" in none|draft|ready) ;; *) echo "pr mode must be none, draft, or ready" >&2; return 1 ;; esac
  case "$workflow" in feature|bugfix|conflict|review) ;; *) echo "workflow must be feature, bugfix, conflict or review" >&2; return 1 ;; esac
  local pr_url=${5:-}
  case $workflow in conflict|review) [[ "$pr_url" =~ ^https://github\.com/$owner/$name/pull/[0-9]+$ ]] \
    || { echo "a $workflow run needs a pull request of $owner/$name, not '$pr_url'" >&2; return 1; } ;; esac
  # ADR review needs a PR to hold the ADR, and is for features only.
  local adr=${4:-${FEATURE_ADR_REVIEW:-always}}
  case "$adr" in always|never) ;; *) echo "the ADR review must be always or never" >&2; return 1 ;; esac
  { [ "$workflow" = feature ] && [ "$pr_mode" != none ]; } || adr=never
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
  local first=intake
  case $workflow in conflict) first=resolve ;; review) first=address ;; esac
  rset "$id" "id=$id" "url=$url" "repo=$owner/$name" "issue=$num" "pr_mode=$pr_mode" "workflow=$workflow" "adr_review=$adr" \
    "pr_url=$pr_url" status=new "phase=$first" "created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)" || return 1
  printf '%s\n' "$id"
}
