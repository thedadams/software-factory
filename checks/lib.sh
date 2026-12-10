# shellcheck shell=bash
# Shared helpers for the feature-from-issue check gates.
#
# Ported from Gas City (my-city/assets/feature-from-issue/checks/lib.sh).
# What changed:
#   - Run state lives in a JSON file in the worker box, <run_dir>/run.json,
#     instead of bead metadata. Keys keep their names (feature.*).
#   - Checks run inside the worker box. The lead streams this file and the
#     check script over stdin (`discobox exec BOX -- bash -s`), so nothing
#     the agent edits in the box changes the check itself.
#   - No check sandbox: no as_user, no Keychain. The TypeSafe key is the
#     box's own TYPESAFE_API_KEY binding (a sentinel the proxy swaps only on
#     requests to api.typesafe.ai).
#
# Exit-code contract (unchanged; the lead's driver reads it):
#   0   pass: the phase is done
#   1   "not yet": spends one attempt; stderr becomes the next attempt's
#       feedback file
#   75  infrastructure unreachable: re-run without spending an attempt
# Every message also goes, with a timestamp and the phase, to
# <run_dir>/checks.log.

set -uo pipefail

RUN_DIR=${FEATURE_RUN_DIR:-$HOME/feature-run}
RUN_STATE="$RUN_DIR/run.json"
PHASE=${FEATURE_PHASE:-?}

CHECK_LOG=${CHECK_LOG:-}
[ -z "$CHECK_LOG" ] && [ -d "$RUN_DIR" ] && CHECK_LOG="$RUN_DIR/checks.log"
# say <message>: stderr, plus checks.log. Safe in $(...) subshells, which is
# where the judges run.
say() {
  echo "feature-check: $*" >&2
  [ -n "$CHECK_LOG" ] && printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PHASE" "$*" >>"$CHECK_LOG" 2>/dev/null
  return 0
}
fail() { say "$*"; exit 1; }
infra() { say "infra: $*"; exit 75; }
note() { say "$*"; }

command -v jq >/dev/null 2>&1 || infra "jq is not on PATH"
command -v git >/dev/null 2>&1 || command -v jj >/dev/null 2>&1 || infra "neither jj nor git is on PATH"

# Credentials bound after a shell started reach it only through
# discobox-access; the checks start fresh, but load them anyway in case the
# binding arrived after the box booted.
if [ -z "${TYPESAFE_API_KEY:-}" ] && command -v discobox-access >/dev/null 2>&1; then
  eval "$(discobox-access env 2>/dev/null)" || true
fi

# ------------------------------------------------------------------ run state

# load_root: read the run state. ROOT_ID names the run in messages.
load_root() {
  [ -f "$RUN_STATE" ] || fail "no run state at $RUN_STATE; the intake phase creates it"
  ROOT_JSON=$(jq -c . "$RUN_STATE" 2>/dev/null) || fail "$RUN_STATE is not valid JSON"
  ROOT_ID=$(root_meta feature.run_id); ROOT_ID=${ROOT_ID:-run}
}

# root_meta <key>: print the key's value, or nothing.
root_meta() { printf '%s' "$ROOT_JSON" | jq -r --arg k "$1" '.[$k] // "" | tostring'; }

# set_root_meta key=value...: merge values into run.json, atomically.
set_root_meta() {
  local args=() kv tmp
  for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
  tmp=$(mktemp "$RUN_DIR/.run.json.XXXXXX") || infra "mktemp in $RUN_DIR failed"
  # $ARGS.named holds every --arg, so one filter merges them all.
  if jq "${args[@]}" '. + $ARGS.named' "$RUN_STATE" >"$tmp" 2>/dev/null && mv "$tmp" "$RUN_STATE"; then
    ROOT_JSON=$(jq -c . "$RUN_STATE")
  else
    rm -f "$tmp"; infra "cannot update $RUN_STATE"
  fi
}

# require_file <key>: the key names an existing, non-empty file.
require_file() {
  local path; path=$(root_meta "$1")
  [ -n "$path" ] || fail "run state $1 is not set"
  [ -s "$path" ] || fail "$1 points at a missing or empty file: $path"
  printf '%s' "$path"
}

# require_headings <file> <heading>...: each "## heading" line is present.
require_headings() {
  local file=$1 h missing=()
  shift
  for h in "$@"; do
    grep -qi "^## $h" "$file" || missing+=("## $h")
  done
  [ ${#missing[@]} -eq 0 ] || fail "$file is missing sections: ${missing[*]}"
}

# ------------------------------------------------------------------ VCS
#
# feature.vcs is "jj" or "git", chosen at intake. The box's clone is a git
# repository; jj runs colocated in it when FEATURE_VCS asks for jj.

vcs() {
  local v; v=$(root_meta feature.vcs)
  case "$v" in
    jj|git) printf '%s' "$v" ;;
    "") printf git ;;
    *) fail "unknown feature.vcs '$v'" ;;
  esac
}

# jj_q <work> <args...>: quiet, non-interactive jj in a workspace.
jj_q() { local w=$1; shift; jj -R "$w" --no-pager --color=never "$@"; }

# vcs_require_committed <work> <base> <branch>: everything is committed,
# conflict-free, ahead of origin's base, and the branch points at the work.
# Prints the commit that holds the work.
vcs_require_committed() {
  local work=$1 base=$2 branch=$3 out ahead head
  if [ "$(vcs)" = jj ]; then
    command -v jj >/dev/null 2>&1 || infra "feature.vcs is jj but jj is not on PATH"
    out=$(jj_q "$work" log --no-graph -r @ -T 'empty' 2>&1) || fail "jj cannot read $work: $out"
    if [ "$out" != true ]; then
      fail "the working-copy commit @ in $work is not empty; finish with 'jj commit' (or remove stray files): $(cd "$work" && jj --no-pager --color=never diff --summary -r @ 2>&1 | head -n 10 | tr '\n' ' ')"
    fi
    out=$(jj_q "$work" log --no-graph -r "($base@origin..@) & conflicts()" -T 'change_id.short() ++ " "' 2>&1) \
      || fail "cannot resolve $base@origin in $work: $out"
    [ -z "$out" ] || fail "commits with unresolved conflicts: $out"
    ahead=$(jj_q "$work" log --no-graph -r "$base@origin..@-" -T '"x\n"' 2>&1) || fail "cannot compare @- with $base@origin: $ahead"
    [ -n "$ahead" ] || fail "no commits ahead of $base@origin"
    head=$(jj_q "$work" log --no-graph -r @- -T 'commit_id' 2>&1) || fail "cannot read @-: $head"
    out=$(jj_q "$work" log --no-graph -r "bookmarks(exact:\"$branch\")" -T 'commit_id' 2>/dev/null)
    [ "$out" = "$head" ] || fail "bookmark $branch is at '${out:-missing}', not @- ($head); run: jj bookmark set $branch -r @-"
  else
    out=$(git -C "$work" status --porcelain 2>&1) || fail "git status failed in $work: $out"
    [ -z "$out" ] || fail "uncommitted changes in $work; commit them (or remove stray files): $(printf '%s' "$out" | head -n 10 | tr '\n' ' ')"
    ahead=$(git -C "$work" rev-list --count "origin/$base..HEAD" 2>&1) || fail "cannot compare HEAD with origin/$base: $ahead"
    [ "$ahead" -gt 0 ] || fail "branch has no commits ahead of origin/$base"
    head=$(git -C "$work" rev-parse HEAD)
  fi
  printf '%s' "$head"
}

# ------------------------------------------------------------------ build gate
#
# Unchanged from Gas City: the verify command runs on the branch tip, in
# place, and with FEATURE_VERIFY_EACH_COMMIT=1 on every earlier commit too,
# oldest first, so the history stays bisectable. Earlier commits are checked
# out in the same clone (jj: a throwaway `jj new <commit>` change; git:
# `git checkout --detach`), and a trap puts the clone back on the tip.
# <run_dir>/verify-probe.state lets the next check finish a restore that a
# killed check left half done.

VERIFY_EACH_COMMIT=${FEATURE_VERIFY_EACH_COMMIT:-0}
# Each run of the verify command (the tip, and each earlier commit) gets
# this long on its own; the lead's limit on the whole check is a backstop.
VERIFY_TIMEOUT=${FEATURE_VERIFY_TIMEOUT:-1800}
PROBE_TAG="feature-check: verifying"
PROBE_WORK="" PROBE_STATE="" PROBE_BRANCH="" PROBE_TIP=""

# probe_restore [recovering]: put the clone back on the branch tip.
probe_restore() {
  local recovering=${1:-} desc id out
  [ -n "$PROBE_STATE" ] && [ -f "$PROBE_STATE" ] || return 0
  if [ "$(vcs)" = jj ]; then
    desc=$(jj_q "$PROBE_WORK" log --no-graph -r @ -T 'description' 2>/dev/null)
    case "$desc" in
      "$PROBE_TAG"*)
        out=$(jj_q "$PROBE_WORK" new "$PROBE_TIP" 2>&1) \
          || { say "cannot move $PROBE_WORK back to $PROBE_TIP: $out"; return 1; } ;;
    esac
    while read -r id <&3; do
      if [ -n "$recovering" ] \
         && [ "$(jj_q "$PROBE_WORK" log --no-graph -r "$id" -T 'empty' 2>/dev/null)" = false ]; then
        note "kept throwaway change $id from an interrupted build check because it has changes; abandon it with 'jj abandon $id' if they are only build output"
        continue
      fi
      jj_q "$PROBE_WORK" abandon "$id" >/dev/null 2>&1 || true
    done 3< <(sed -n 's/^probe=//p' "$PROBE_STATE")
  else
    if [ "$(git -C "$PROBE_WORK" symbolic-ref -q --short HEAD 2>/dev/null)" != "$PROBE_BRANCH" ]; then
      git -C "$PROBE_WORK" reset -q --hard 2>/dev/null
      git -C "$PROBE_WORK" clean -q -fd 2>/dev/null
      out=$(git -C "$PROBE_WORK" checkout -q "$PROBE_BRANCH" 2>&1) \
        || { say "cannot move $PROBE_WORK back to $PROBE_BRANCH: $out"; return 1; }
    fi
  fi
  rm -f "$PROBE_STATE"
}

# probe_recover <work> <run_dir> <branch>: finish an interrupted restore.
probe_recover() {
  PROBE_WORK=$1 PROBE_STATE="$2/verify-probe.state" PROBE_BRANCH=$3
  [ -f "$PROBE_STATE" ] || return 0
  PROBE_TIP=$(sed -n 's/^tip=//p' "$PROBE_STATE")
  [ -n "$PROBE_TIP" ] || { rm -f "$PROBE_STATE"; return 0; }
  probe_restore recovering \
    || fail "$PROBE_WORK is still on an earlier commit from an interrupted build check; move it back to the tip ($PROBE_TIP) of $PROBE_BRANCH"
  note "restored $PROBE_WORK to the tip of $PROBE_BRANCH after an interrupted build check"
}

# earlier_commits <work> <base>: the branch's commits before the tip,
# oldest first, skipping empty ones (they build like their parent).
earlier_commits() {
  local work=$1 base=$2
  if [ "$(vcs)" = jj ]; then
    jj_q "$work" log --no-graph --reversed \
      -r "($base@origin..@-) ~ @- ~ empty()" -T 'commit_id ++ "\n"'
  else
    git -C "$work" rev-list --reverse "origin/$base..HEAD" | sed '$d' | while read -r c; do
      [ "$(git -C "$work" rev-parse "$c^{tree}")" = "$(git -C "$work" rev-parse "$c^1^{tree}" 2>/dev/null)" ] || echo "$c"
    done
  fi
}

# adr_only <work> <commit>: the commit changes nothing but the run's ADR.
# Verifying it only re-verifies its parent, so it is skipped.
adr_only() {
  local adr paths
  adr=$(root_meta feature.adr.repo_path)
  case $adr in ""|*/../*|../*|/*) return 1 ;; *.md) ;; *) return 1 ;; esac
  if [ "$(vcs)" = jj ]; then paths=$(jj_q "$1" diff -r "$2" --name-only 2>/dev/null) || return 1
  else paths=$(git -C "$1" diff-tree --no-commit-id --name-only -r "$2" 2>/dev/null) || return 1; fi
  [ "$paths" = "$adr" ]
}

# verify_at <work> <cmd> <log>: run the verify command in a login shell, so
# the repository's toolchain (direnv, mise, nix) is on PATH as it is for the
# agent. Exit 124: it ran past FEATURE_VERIFY_TIMEOUT.
verify_at() {
  ( cd "$1" && timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -lc "$2" ) >"$3" 2>&1
}

# run_verify <label>: the deterministic build gate.
run_verify() {
  local label=$1 work cmd run_dir base branch head log rc status stamp commits c n=0 skipped=0 subject out
  work=$(root_meta feature.work_dir)
  cmd=$(root_meta feature.verify_command)
  run_dir=$(root_meta feature.run_dir)
  base=$(root_meta feature.base_branch)
  branch=$(root_meta feature.branch)

  [ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing or not a directory: '$work'"
  [ -n "$cmd" ] || fail "feature.verify_command is empty"
  [ -n "$run_dir" ] && [ -d "$run_dir" ] || fail "feature.run_dir is missing: '$run_dir'"
  [ -n "$base" ] || fail "feature.base_branch is empty"
  [ -n "$branch" ] || fail "feature.branch is empty"

  probe_recover "$work" "$run_dir" "$branch"
  head=$(vcs_require_committed "$work" "$base" "$branch") || exit $?

  stamp=$(date +%Y%m%dT%H%M%S)
  log="$run_dir/verify-$label-$stamp.log"
  verify_at "$work" "$cmd" "$log"
  rc=$?
  status=fail; [ "$rc" -eq 0 ] && status=pass
  set_root_meta \
    "feature.verify.status=$status" \
    "feature.verify.exit_code=$rc" \
    "feature.verify.last_log=$log" \
    "feature.verify.head=$head" \
    "feature.verify.failed_commit="

  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 127 ] && echo "feature-check: exit 127 usually means a tool is missing from PATH; check the repository's toolchain setup in the box" >&2
    if [ "$rc" -eq 124 ]; then
      echo "feature-check: verify did not finish within ${VERIFY_TIMEOUT}s (FEATURE_VERIFY_TIMEOUT) at the tip: $cmd. Look for a hang (a test waiting on input, a server never stopped); if it is just slow, a person must raise the limit." >&2
    fi
    echo "feature-check: verify failed (exit $rc): $cmd" >&2
    echo "feature-check: full log: $log" >&2
    tail -n 40 "$log" >&2
    exit 1
  fi

  if [ "$VERIFY_EACH_COMMIT" = 1 ]; then
    commits=$(earlier_commits "$work" "$base") || fail "cannot list the branch's commits in $work: $commits"
    if [ -n "$commits" ]; then
      PROBE_TIP=$head
      printf 'tip=%s\n' "$head" >"$PROBE_STATE" || infra "cannot write $PROBE_STATE"
      [ "$(vcs)" = jj ] && printf 'probe=%s\n' "$(jj_q "$work" log --no-graph -r @ -T 'change_id' 2>/dev/null)" >>"$PROBE_STATE"
      trap 'probe_restore' EXIT
      for c in $commits; do
        if adr_only "$work" "$c"; then skipped=$((skipped + 1)); continue; fi
        n=$((n + 1))
        if [ "$(vcs)" = jj ]; then
          subject=$(jj_q "$work" log --no-graph -r "$c" -T 'description.first_line()' 2>/dev/null)
          out=$(jj_q "$work" new "$c" -m "$PROBE_TAG ${c:0:12} (if this is left over from an interrupted check: jj new ${head:0:12}, then jj abandon this change)" 2>&1) \
            || fail "cannot check out ${c:0:12} in $work: $out"
          printf 'probe=%s\n' "$(jj_q "$work" log --no-graph -r @ -T 'change_id' 2>/dev/null)" >>"$PROBE_STATE"
        else
          subject=$(git -C "$work" log -1 --format=%s "$c" 2>/dev/null)
          git -C "$work" reset -q --hard 2>/dev/null; git -C "$work" clean -q -fd 2>/dev/null
          out=$(git -C "$work" checkout -q --detach "$c" 2>&1) || fail "cannot check out ${c:0:12} in $work: $out"
        fi
        log="$run_dir/verify-$label-$stamp-${c:0:12}.log"
        verify_at "$work" "$cmd" "$log"
        rc=$?
        if [ "$rc" -ne 0 ]; then
          probe_restore || fail "verify failed at ${c:0:12}, and the clone could not be moved back to the tip; see above"
          trap - EXIT
          set_root_meta \
            "feature.verify.status=fail" \
            "feature.verify.exit_code=$rc" \
            "feature.verify.last_log=$log" \
            "feature.verify.failed_commit=$c"
          if [ "$rc" -eq 124 ]; then
            echo "feature-check: the tip passes, but at commit ${c:0:12} \"$subject\" the verify command did not finish within ${VERIFY_TIMEOUT}s (FEATURE_VERIFY_TIMEOUT): $cmd. Look for a hang in that commit; if it is just slow, a person must raise the limit." >&2
          fi
          echo "feature-check: the tip passes, but commit ${c:0:12} \"$subject\" does not pass the verify command on its own (exit $rc): $cmd" >&2
          echo "feature-check: every commit on the branch must build and pass by itself, so the history stays bisectable. Fix it in that commit rather than in a later one: jj: make the fix in a new change, then 'jj squash --into <that change>' (or 'jj absorb'); git: 'git commit --fixup ${c:0:12}', then 'GIT_SEQUENCE_EDITOR=: git rebase -i --autosquash origin/$base'. If a later commit is what makes it pass, reorder or combine the commits." >&2
          echo "feature-check: full log: $log" >&2
          tail -n 40 "$log" >&2
          exit 1
        fi
      done
      probe_restore || fail "every commit passed, but the clone could not be moved back to the tip; see above"
      trap - EXIT
    fi
    echo "verify passed at ${head:0:12} and at each of the $n earlier commits$([ "$skipped" -gt 0 ] && echo " ($skipped that change only the ADR skipped)"): $cmd"
    return 0
  fi
  echo "verify passed at ${head:0:12}: $cmd"
}

# ------------------------------------------------------------------ reproduction
#
# The bugfix workflow's reproduction: a script, <run_dir>/repro/repro.sh,
# run from the clone's root in a login shell. Its exit code is the answer:
#   1     the bug is present
#   0     the bug is absent (the expected behavior)
#   other the script itself is broken
# The reproduce check confirms it exits 1 on the untouched base and records
# a hash of the repro directory. The lead keeps that hash and hands it back
# as FEATURE_REPRO_SHA256, so the fix checks run the same reproduction, not
# one edited until it passes.

# repro_sum <dir>: one hash over every file in the directory.
repro_sum() {
  local sha
  if command -v sha256sum >/dev/null 2>&1; then sha=(sha256sum); else sha=(shasum -a 256); fi
  ( cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 "${sha[@]}" ) | "${sha[@]}" | cut -d' ' -f1
}

# vcs_require_pristine <work> <base>: the clone is exactly the base, with
# no changes on top, so a reproduction runs against the unfixed code.
vcs_require_pristine() {
  local work=$1 base=$2 out want
  if [ "$(vcs)" = jj ]; then
    command -v jj >/dev/null 2>&1 || infra "feature.vcs is jj but jj is not on PATH"
    out=$(jj_q "$work" log --no-graph -r @ -T 'empty' 2>&1) || fail "jj cannot read $work: $out"
    [ "$out" = true ] || fail "the working copy in $work has changes; the reproduce phase must not change the clone (keep the reproduction in <run_dir>/repro/): $(cd "$work" && jj --no-pager --color=never diff --summary -r @ 2>&1 | head -n 10 | tr '\n' ' ')"
    out=$(jj_q "$work" log --no-graph -r @- -T 'commit_id' 2>&1) || fail "cannot read @- in $work: $out"
    want=$(jj_q "$work" log --no-graph -r "$base@origin" -T 'commit_id' 2>&1) || fail "cannot resolve $base@origin in $work: $want"
    [ "$out" = "$want" ] || fail "the clone is not on $base@origin; reproduce against the unfixed base: jj new $base@origin"
  else
    out=$(git -C "$work" status --porcelain 2>&1) || fail "git status failed in $work: $out"
    [ -z "$out" ] || fail "uncommitted changes in $work; the reproduce phase must not change the clone (keep the reproduction in <run_dir>/repro/): $(printf '%s' "$out" | head -n 10 | tr '\n' ' ')"
    out=$(git -C "$work" rev-parse HEAD 2>&1) || fail "cannot read HEAD in $work: $out"
    want=$(git -C "$work" rev-parse "origin/$base" 2>&1) || fail "cannot resolve origin/$base in $work: $want"
    [ "$out" = "$want" ] || fail "the clone is not at origin/$base; reproduce against the unfixed base: git checkout --detach origin/$base"
  fi
}

# run_repro <label> <present|absent>: run the reproduction and require the
# bug to be present (the reproduce phase) or absent (the fix gates).
run_repro() {
  local label=$1 want=$2 work run_dir script dir sum frozen log rc
  work=$(root_meta feature.work_dir)
  run_dir=$(root_meta feature.run_dir)
  [ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing or not a directory: '$work'"
  [ -n "$run_dir" ] && [ -d "$run_dir" ] || fail "feature.run_dir is missing: '$run_dir'"
  script=$(require_file feature.repro.path) || exit
  dir=$(dirname "$script")
  case "$dir" in "$work"|"$work"/*) fail "the reproduction must live outside the clone, in <run_dir>/repro/, not $dir" ;; esac
  sum=$(repro_sum "$dir") || infra "cannot hash $dir"
  if [ "$want" = absent ]; then
    frozen=${FEATURE_REPRO_SHA256:-$(root_meta feature.repro.sha256)}
    [ -n "$frozen" ] || fail "no confirmed reproduction is on record; the reproduce phase records it"
    [ "$sum" = "$frozen" ] || fail "the reproduction in $dir changed after the reproduce phase confirmed it. It is frozen: restore it exactly, and fix the code, not the reproduction"
  fi
  log="$run_dir/repro-$label-$(date +%Y%m%dT%H%M%S).log"
  ( cd "$work" && bash -lc 'bash "$1"' _ "$script" ) >"$log" 2>&1
  rc=$?
  set_root_meta "feature.repro.last_exit=$rc" "feature.repro.last_log=$log"
  case "$want:$rc" in
    present:1)
      set_root_meta "feature.repro.sha256=$sum"
      echo "reproduced: $script exits 1 on the base (log $log)" ;;
    absent:0)
      echo "the bug no longer reproduces: $script exits 0 (log $log)" ;;
    present:0)
      echo "feature-check: the reproduction exits 0 on the unfixed base, so it does not show the bug. Make it exit 1 while the bug is present. Log: $log" >&2
      tail -n 40 "$log" >&2; exit 1 ;;
    absent:1)
      echo "feature-check: the bug still reproduces: $script exits 1 on the branch tip. Fix the code until it exits 0. Log: $log" >&2
      tail -n 40 "$log" >&2; exit 1 ;;
    *)
      echo "feature-check: the reproduction itself failed (exit $rc, neither 0 nor 1); it must exit 1 while the bug is present, 0 once it is fixed, and nothing else. Log: $log" >&2
      tail -n 40 "$log" >&2; exit 1 ;;
  esac
}

# ------------------------------------------------------------------ ADR
#
# The feature workflow's ADR: written in <run_dir>/adr.md, reviewed there by
# the design reviewers, then published into the clone at
# feature.adr.repo_path and reviewed by a person in a draft PR. When the
# person approves it, the lead keeps its hash (as for the bugfix
# reproduction) and hands it to the implement and code review checks as
# FEATURE_ADR_SHA256, so the code is built against the ADR that was
# approved.

# shellcheck disable=SC2034 # read by plan-ready.sh
ADR_REVIEW=${FEATURE_ADR_REVIEW:-never}

# file_sum <file>: the file's sha256.
file_sum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# adr_repo_file: the ADR's absolute path in the clone, after checking that
# feature.adr.repo_path is a plain relative path.
adr_repo_file() {
  local rel work
  rel=$(root_meta feature.adr.repo_path) work=$(root_meta feature.work_dir)
  [ -n "$rel" ] || fail "feature.adr.repo_path is not set"
  case "/$rel/" in //*|*/../*|*/./*) fail "feature.adr.repo_path must be a relative path inside the repository, got '$rel'" ;; esac
  case "$rel" in *.md) ;; *) fail "feature.adr.repo_path must name a .md file, got '$rel'" ;; esac
  [ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing: '$work'"
  printf '%s/%s' "$work" "$rel"
}

# require_adr_unchanged: the ADR in the clone is the one the person
# approved. A no-op when there was no ADR review.
require_adr_unchanged() {
  local file
  [ -n "${FEATURE_ADR_SHA256:-}" ] || return 0
  file=$(adr_repo_file) || exit
  [ -f "$file" ] || fail "the approved ADR is gone from $file; restore it"
  [ "$(file_sum "$file")" = "$FEATURE_ADR_SHA256" ] \
    || fail "the ADR at $file changed after a person approved it. Restore it exactly; if the approved decision cannot be built, stop the phase for a person instead of changing it"
}

# ------------------------------------------------------------------ judging
#
# Unchanged: closed yes/no judgments go to TypeSafe's Jev model first, and
# anything unsure or failing escalates to headless Claude Code.
#   TYPESAFE_API_KEY              the box's binding (a sentinel)
#   TYPESAFE_BASE_URL             default https://api.typesafe.ai
#   FEATURE_JUDGE                 auto (default) | jev | llm | off
#   FEATURE_JEV_MODEL             default jev-1.14.0 (pinned)
#   FEATURE_JUDGE_ACCEPT          yes when p >= this (default 0.8)
#   FEATURE_JUDGE_REJECT          no when p <= this (default 0.2)
#   FEATURE_JUDGE_FALLBACK_MODEL  claude --model for the fallback (default haiku)
#   FEATURE_JUDGE_STATE_MAX       max characters per evidence file (default 24000)

JUDGE_MODE=${FEATURE_JUDGE:-auto}
JEV_MODEL=${FEATURE_JEV_MODEL:-jev-1.14.0}
JUDGE_ACCEPT=${FEATURE_JUDGE_ACCEPT:-0.8}
JUDGE_REJECT=${FEATURE_JUDGE_REJECT:-0.2}
JUDGE_FALLBACK_MODEL=${FEATURE_JUDGE_FALLBACK_MODEL:-haiku}
JUDGE_STATE_MAX=${FEATURE_JUDGE_STATE_MAX:-24000}
JEV_URL="${TYPESAFE_BASE_URL:-https://api.typesafe.ai}/v1/systemone"

# judge_state <name=file>...: a JSON object of named, truncated evidence.
judge_state() {
  local json='{}' pair
  for pair in "$@"; do
    json=$(jq -c --arg k "${pair%%=*}" --rawfile v "${pair#*=}" --argjson m "$JUDGE_STATE_MAX" \
      '. + {($k): ($v[0:$m])}' <<<"$json") || return 1
  done
  printf '%s' "$json"
}

# jev_noul <instructions> <when-true> <when-false> <state-json>: print P(yes).
jev_noul() {
  local body resp
  command -v curl >/dev/null 2>&1 || { note "jev skipped: curl is not on PATH"; return 1; }
  [ -n "${TYPESAFE_API_KEY:-}" ] || { note "jev skipped: TYPESAFE_API_KEY is not bound to this box"; return 1; }
  body=$(jq -nc --arg m "$JEV_MODEL" --arg i "$1" --arg t "$2" --arg f "$3" --argjson s "$4" \
    '{model: $m, state: $s, questions: {q: {type: "noul", instructions: $i, criteria: {true: $t, false: $f}}}}') || return 1
  # The key goes in through a config on a file descriptor, never argv. In a
  # box it is a sentinel anyway, but keep the habit.
  resp=$(printf '%s' "$body" | curl -sS --fail-with-body --max-time 30 \
    -K <(printf 'header = "Authorization: Bearer %s"\n' "$TYPESAFE_API_KEY") \
    -H 'Content-Type: application/json' --data-binary @- "$JEV_URL" 2>&1) \
    || { note "jev request failed: $(printf '%s' "$resp" | head -c 200)"; return 1; }
  jq -er '.answers.q | select(.type == "noul") | .noul | numbers' <<<"$resp" 2>/dev/null \
    || { note "jev gave no noul answer: $(printf '%s' "$resp" | head -c 200)"; return 1; }
}

# llm_noul <instructions> <when-true> <when-false> <state-json>: print 1 or 0.
llm_noul() {
  local out err rc detail bin
  bin=${FEATURE_CLAUDE_BIN:-$(command -v claude 2>/dev/null)}
  [ -n "$bin" ] && [ -x "$bin" ] || { note "llm skipped: claude is not on PATH"; return 1; }
  err=$(mktemp) || { note "llm skipped: mktemp failed"; return 1; }
  out=$(printf '%s' "$4" | "$bin" -p --model "$JUDGE_FALLBACK_MODEL" \
      --tools "" --strict-mcp-config --setting-sources "" --disable-slash-commands \
      --no-session-persistence --output-format json \
      --json-schema '{"type":"object","properties":{"answer":{"type":"boolean"}},"required":["answer"]}' \
      "$(printf 'You are a strict, impartial judge. Stdin is a JSON object of evidence.\nQuestion: %s\nAnswer true when: %s\nAnswer false when: %s' "$1" "$2" "$3")" 2>"$err")
  rc=$?
  if [ "$rc" -eq 0 ] && jq -er '.structured_output.answer | if . == true then "1" elif . == false then "0" else error end' <<<"$out" 2>/dev/null; then
    rm -f "$err"; return 0
  fi
  detail=$(jq -r 'select(.is_error == true or .structured_output == null) | .result // .subtype // empty' <<<"$out" 2>/dev/null | head -c 300)
  [ -n "$detail" ] || detail=$( { tail -c 300 "$err"; printf '%s' "$out" | tail -c 200; } | tr '\n' ' ')
  note "llm judge failed (exit $rc, model $JUDGE_FALLBACK_MODEL): ${detail:-no output}"
  rm -f "$err"; return 1
}

# judge_noul <instructions> <when-true> <when-false> <state-json>
# Prints "<yes|no|unknown> <jev|llm|none> <p>".
judge_noul() {
  local p
  if [ "$JUDGE_MODE" = auto ] || [ "$JUDGE_MODE" = jev ]; then
    if p=$(jev_noul "$@"); then
      if awk -v p="$p" -v t="$JUDGE_ACCEPT" 'BEGIN { exit !(p >= t) }'; then echo "yes jev $p"; return; fi
      if awk -v p="$p" -v t="$JUDGE_REJECT" 'BEGIN { exit !(p <= t) }'; then echo "no jev $p"; return; fi
      note "jev is unsure (p=$p); escalating"
    fi
    [ "$JUDGE_MODE" = jev ] && { echo "unknown none -"; return; }
  fi
  if [ "$JUDGE_MODE" != off ] && p=$(llm_noul "$@"); then
    if [ "$p" = 1 ]; then echo "yes llm 1"; else echo "no llm 0"; fi
    return
  fi
  echo "unknown none -"
}

# ------------------------------------------------------------------ review rounds

# round_dir <phase-dir>: the directory of the round the lead is checking.
# The lead passes FEATURE_ATTEMPT; without it, the highest attempt-N.
round_dir() {
  local d n best=0
  if [ -n "${FEATURE_ATTEMPT:-}" ]; then printf '%s/attempt-%s' "$1" "$FEATURE_ATTEMPT"; return 0; fi
  for d in "$1"/attempt-*; do
    n=${d##*attempt-}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "$n" -gt "$best" ] && best=$n
  done
  [ "$best" -gt 0 ] || return 1
  printf '%s/attempt-%s' "$1" "$best"
}

# self_verdict <review-file>: the reviewer's own verdict as yes (blocking)
# or no. Anything unreadable counts as blocking.
self_verdict() {
  local v
  v=$(awk '/^## /{ s = (tolower($0) ~ /^## verdict/) ; next } s && NF { print; exit }' "$1" | tr '[:upper:]' '[:lower:]')
  v=$(printf '%s' "$v" | tr -c 'a-z_\n' ' ' | awk '{ print $1; exit }')
  case "$v" in approve|approved) echo no ;; *) echo yes ;; esac
}

# judge_review_round <phase-dir> <key> <pass-value> <block-value> <lane>...
# Judges every lane review in the round. Passes only when no lane needs
# changes; records the verdict and each lane's judgment in run.json.
judge_review_round() {
  local phase=$1 key=$2 pass=$3 block=$4 dir lane file res decision by p state
  local blocking=() judged=()
  shift 4
  dir=$(round_dir "$phase") || fail "no review round found under $phase"
  for lane in "$@"; do
    file="$dir/$lane.md"
    [ -s "$file" ] || fail "review $file is missing or empty"
    state=$(judge_state "review=$file") || fail "cannot read $file"
    res=$(judge_noul \
      "This is one reviewer's report. Decide whether the work must change before it can be accepted. The reviewer's own verdict line is evidence, but the findings decide." \
      "The report lists at least one blocker or major finding, or a required change, that is still open." \
      "The report has only minor findings or none, and nothing it requires is still open." \
      "$state")
    read -r decision by p <<<"$res"
    if [ "$decision" = unknown ]; then
      decision=$(self_verdict "$file"); by=self; p=-
      note "no judge available for $lane; using the reviewer's own verdict"
    fi
    judged+=("$lane:$decision:$by:$p")
    [ "$decision" = yes ] && blocking+=("$lane")
  done
  if [ ${#blocking[@]} -eq 0 ]; then
    set_root_meta "$key=$pass" "$key.round=$dir" "$key.judged=${judged[*]}"
    echo "$key: $pass (${judged[*]})"
    return 0
  fi
  set_root_meta "$key=$block" "$key.round=$dir" "$key.judged=${judged[*]}" "$key.blocking=${blocking[*]}"
  fail "$key: $block; lanes with open blocker or major findings: ${blocking[*]} (reviews in $dir); another round will run"
}

# shellcheck disable=SC2034 # read by each check, to skip loading lib.sh twice
FEATURE_LIB_LOADED=1
