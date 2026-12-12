#!/usr/bin/env bash
# Offline tests for the feature-from-issue check gates.
#
# Ported from Gas City (my-city/assets/feature-from-issue/tests/
# check-gates.test.sh). The run state is a run.json in FEATURE_RUN_DIR, as
# in a worker box, and real throwaway git repositories stand in for the
# box's clone. Exit code is the verdict. Run: bash tests/checks.test.sh
# (VERBOSE=1 also prints each passing check's output.)

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECKS="$HERE/../checks"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin"

# Stub Jev (curl): P(yes) is 0.95 when the evidence holds a blocker or major
# finding or the word BLOCKING, 0.5 when it says UNSURE, else 0.05.
# STUB_JEV_DOWN=1 makes the request fail.
cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
body=$(cat)
[ "${STUB_JEV_DOWN:-0}" = 1 ] && { echo '{"detail":"overloaded"}'; exit 22; }
p=0.05
case "$body" in *UNSURE*) p=0.5 ;; *'[blocker]'*|*'[major]'*|*BLOCKING*) p=0.95 ;; esac
printf '{"model":"jev-1.14.0","answers":{"q":{"type":"noul","noul":%s}},"usage":{"input_tokens":120,"output_tokens":12}}' "$p"
EOF
# Stub fallback LLM (claude -p). STUB_LLM_DOWN=1 makes it fail the way
# Claude Code does at a usage limit: an error result on stdout, exit 1.
cat >"$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
body=$(cat)
[ "${STUB_LLM_DOWN:-0}" = 1 ] && { echo '{"type":"result","is_error":true,"result":"You have hit your limit"}'; exit 1; }
a=false
case "$body" in *'[blocker]'*|*'[major]'*|*BLOCKING*) a=true ;; esac
printf '{"structured_output":{"answer":%s},"is_error":false}' "$a"
EOF
chmod +x "$T/bin/curl" "$T/bin/claude"
export PATH="$T/bin:$PATH" FEATURE_RUN_DIR="$T/run" FEATURE_PHASE=test TYPESAFE_API_KEY=test-key

reset_state() { mkdir -p "$T/run"; echo '{"feature.run_id":"run-1"}' >"$T/run/run.json"; }
set_meta() { jq --arg k "${1%%=*}" --arg v "${1#*=}" '.[$k] = $v' "$T/run/run.json" >"$T/run/run.tmp" && mv "$T/run/run.tmp" "$T/run/run.json"; }
get_meta() { jq -r --arg k "$1" '.[$k] // ""' "$T/run/run.json"; }

# --- a repo with an origin, a base branch, and a feature worktree -----------
make_repo() {
  rm -rf "$T/origin.git" "$T/fork.git" "$T/rig" "$T/work"
  git init -q --bare -b main "$T/origin.git"
  git init -q --bare -b main "$T/fork.git"
  git clone -q "$T/origin.git" "$T/rig" 2>/dev/null
  git -C "$T/rig" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "chore: base"
  git -C "$T/rig" push -q origin main
  git -C "$T/rig" remote add push "$T/fork.git"
  git -C "$T/rig" worktree add -q -b feature/1-x "$T/work" origin/main
  mkdir -p "$T/run"
  set_meta "feature.work_dir=$T/work"
  set_meta "feature.branch=feature/1-x"
  set_meta "feature.base_branch=main"
  set_meta "feature.push_repo=me/widget"
  set_meta "feature.run_dir=$T/run"
}
commit_work() { git -C "$T/work" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat: x"; }

# --- assertions --------------------------------------------------------------
PASS=0 FAILED=0
EXPECT_ENV=()   # env(1) arguments for the next expect, e.g. to mimic the sandbox
expect() { # expect <exit-code> <name> <script>
  local want=$1 name=$2 script=$3 got out
  if [ ${#EXPECT_ENV[@]} -gt 0 ]; then out=$(env "${EXPECT_ENV[@]}" "$CHECKS/$script" 2>&1); got=$?
  else out=$("$CHECKS/$script" 2>&1); got=$?; fi
  if [ "$got" -eq "$want" ]; then PASS=$((PASS + 1)); echo "ok   $name"
    [ "${VERBOSE:-0}" = 1 ] && printf '     %s\n' "$out"
  else FAILED=$((FAILED + 1)); echo "FAIL $name: want exit $want, got $got"; printf '     %s\n' "$out"; fi
}
expect_meta() { # expect_meta <key> <value> <name>
  if [ "$(get_meta "$1")" = "$2" ]; then PASS=$((PASS + 1)); echo "ok   $3"
  else FAILED=$((FAILED + 1)); echo "FAIL $3: $1='$(get_meta "$1")', want '$2'"; fi
}

# --- intake-recorded ---------------------------------------------------------
reset_state
expect 1 "intake: no verdict fails" intake-recorded.sh
mkdir -p "$T/run"
printf '## Verdict\nready_to_build\n## Summary\n## Acceptance criteria\n1. x\n## Open questions\nNone\n' >"$T/run/intake.md"
set_meta feature.intake.verdict=ready_to_build
set_meta "feature.run_dir=$T/run"
set_meta "feature.intake.path=$T/run/intake.md"
expect 1 "intake: missing feature.vcs fails" intake-recorded.sh
set_meta feature.vcs=jj
expect 0 "intake: complete intake passes" intake-recorded.sh
expect_meta feature.intake.consistency "no:jev:0.05" "intake: consistency judged by jev"
printf '## Verdict\nready_to_build\n## Summary\n## Acceptance criteria\n1. x\n## Open questions\n- BLOCKING: which API version?\n' >"$T/run/intake.md"
expect 1 "intake: ready_to_build with blocking questions fails" intake-recorded.sh
STUB_JEV_DOWN=1 STUB_LLM_DOWN=1 expect 0 "intake: no judge available skips the consistency gate" intake-recorded.sh
set_meta feature.intake.verdict=maybe
expect 1 "intake: unknown verdict fails" intake-recorded.sh
set_meta feature.intake.verdict=needs_info
expect 0 "intake: negative verdict still counts as recorded" intake-recorded.sh
printf '## Verdict\n' >"$T/run/intake.md"
expect 1 "intake: missing sections fail" intake-recorded.sh

# --- gate-open ---------------------------------------------------------------
reset_state
set_meta "feature.run_dir=$T/run"
set_meta feature.intake.verdict=needs_info
expect 1 "gate: negative verdict stays closed" gate-open.sh
set_meta feature.intake.verdict=ready_to_build
expect 0 "gate: ready opens (no lock: one box per issue)" gate-open.sh

# --- workspace-ready ---------------------------------------------------------
reset_state; make_repo
expect 1 "workspace: missing verify command fails" workspace-ready.sh
set_meta "feature.verify_command=true"
expect 0 "workspace: ready clone passes" workspace-ready.sh
set_meta feature.branch=feature/other
expect 1 "workspace: wrong branch fails" workspace-ready.sh
set_meta feature.branch=feature/1-x
git -C "$T/rig" remote rename push fork
expect 1 "workspace: no push remote fails" workspace-ready.sh
git -C "$T/rig" remote rename fork push
git -C "$T/rig" remote set-url push https://github.com/acme/widget.git
expect 1 "workspace: a push remote on GitHub that is not feature.push_repo fails" workspace-ready.sh
git -C "$T/rig" remote set-url push https://github.com/me/widget.git
expect 0 "workspace: a push remote on GitHub that is feature.push_repo passes" workspace-ready.sh
git -C "$T/rig" remote set-url push "$T/fork.git"

# --- plan-ready --------------------------------------------------------------
reset_state
mkdir -p "$T/run"
printf '%s\n' "## Problem" "## Acceptance criteria" "## Approach" "## Changes" \
  "## Alternatives considered" "## Test plan" "## Security considerations" \
  "## Risks and rollback" "## Out of scope" >"$T/run/plan.md"
set_meta "feature.plan_path=$T/run/plan.md"
expect 0 "plan: all sections pass" plan-ready.sh
sed -i.bak '/Security considerations/d' "$T/run/plan.md"
expect 1 "plan: missing security section fails" plan-ready.sh

# --- design-review-approved (judged review round) ---------------------------
review() { # review <file> <verdict> <findings>
  mkdir -p "$(dirname "$1")"
  printf '## Verdict\n%s\n## Findings\n%s\n## Required changes\nNone\n' "$2" "$3" >"$1"
}
reset_state
set_meta "feature.plan_path=$T/run/plan.md"
set_meta "feature.run_dir=$T/run"
rm -rf "$T/run/design-review"
expect 1 "design review: no round fails" design-review-approved.sh
for l in architecture testing security; do review "$T/run/design-review/attempt-1/$l.md" approved "- [minor] nit"; done
review "$T/run/design-review/attempt-1/security.md" changes_required "- [major] no authz on the new endpoint"
expect 1 "design review: a major finding iterates" design-review-approved.sh
expect_meta feature.design_review.verdict iterate "design review: verdict recorded as iterate"
expect_meta feature.design_review.verdict.blocking security "design review: blocking lane recorded"
for l in architecture testing security; do review "$T/run/design-review/attempt-2/$l.md" approved "- [minor] nit"; done
expect 0 "design review: clean latest round approves" design-review-approved.sh
expect_meta feature.design_review.verdict approved "design review: verdict recorded as approved"
review "$T/run/design-review/attempt-10/testing.md" approved "- [minor] nit"
expect 1 "design review: round 10 sorts after round 2 (missing lanes fail)" design-review-approved.sh
FEATURE_ATTEMPT=2 expect 0 "design review: the lead's attempt picks the round" design-review-approved.sh
FEATURE_ATTEMPT=1 expect 1 "design review: an earlier round is judged as it was" design-review-approved.sh
rm -rf "$T/run/design-review/attempt-10"

# --- judge escalation ---------------------------------------------------------
review "$T/run/design-review/attempt-2/testing.md" approved "- [minor] UNSURE whether this matters"
expect 0 "judge: jev unsure escalates to the llm" design-review-approved.sh
expect_meta feature.design_review.verdict.judged "architecture:no:jev:0.05 testing:no:llm:0 security:no:jev:0.05" "judge: escalation recorded"
STUB_JEV_DOWN=1 expect 0 "judge: jev down falls back to the llm" design-review-approved.sh
review "$T/run/design-review/attempt-2/testing.md" changes_required "- [minor] UNSURE"
STUB_JEV_DOWN=1 STUB_LLM_DOWN=1 expect 1 "judge: no judge falls back to the reviewer's verdict" design-review-approved.sh
expect_meta feature.design_review.verdict.blocking testing "judge: self verdict recorded"
FEATURE_JUDGE=off expect 1 "judge: FEATURE_JUDGE=off uses reviewer verdicts" design-review-approved.sh
review "$T/run/design-review/attempt-2/testing.md" approved "- [minor] nit"

# --- reviewer verdict fallback: plan reviews write approve/iterate -----------
for l in architecture testing security; do review "$T/run/design-review/attempt-3/$l.md" approve "- [minor] nit"; done
FEATURE_JUDGE=off expect 0 "self verdict: plan review 'approve' passes" design-review-approved.sh
review "$T/run/design-review/attempt-3/testing.md" "**Approve** (two minor nits)" "- [minor] nit"
FEATURE_JUDGE=off expect 0 "self verdict: decorated 'approve' passes" design-review-approved.sh
review "$T/run/design-review/attempt-3/testing.md" iterate "- [minor] nit"
FEATURE_JUDGE=off expect 1 "self verdict: 'iterate' blocks" design-review-approved.sh
review "$T/run/design-review/attempt-3/testing.md" "not approved" "- [minor] nit"
FEATURE_JUDGE=off expect 1 "self verdict: 'not approved' blocks" design-review-approved.sh
review "$T/run/design-review/attempt-3/testing.md" approve "- [minor] nit"

# --- judges say why they did not answer --------------------------------------
log_has() { # log_has <name> <text>: checks.log in the run dir contains text
  if grep -qF -- "$2" "$T/run/checks.log" 2>/dev/null; then PASS=$((PASS + 1)); echo "ok   $1"
  else FAILED=$((FAILED + 1)); echo "FAIL $1: checks.log lacks '$2'"; sed 's/^/     /' "$T/run/checks.log" 2>/dev/null | tail -n 5; fi
}
rm -f "$T/run/checks.log"
TYPESAFE_API_KEY='' STUB_LLM_DOWN=1 expect 0 "notes: no judge, approvals still pass" design-review-approved.sh
log_has "notes: a missing key is explained" "jev skipped: TYPESAFE_API_KEY is not bound to this box"
log_has "notes: the LLM's own error is kept" "llm judge failed (exit 1, model haiku): You have hit your limit"
log_has "notes: entries carry the phase" " test no judge available for architecture"

# --- settings come from the lead, in the environment ---------------------------
FEATURE_JUDGE=off expect 0 "settings: FEATURE_JUDGE=off from the environment" design-review-approved.sh
expect_meta feature.design_review.verdict.judged "architecture:no:self:- testing:no:self:- security:no:self:-" "settings: reviewers' own verdicts used"
rm -rf "$T/run/design-review/attempt-3"

# --- verify-build (git) ------------------------------------------------------
reset_state; make_repo
set_meta feature.vcs=git
set_meta "feature.verify_command=true"
expect 1 "verify: no commits ahead of base fails" verify-build.sh
commit_work
expect 0 "verify: committed + green passes" verify-build.sh
expect_meta feature.verify.status pass "verify: status recorded as pass"
touch "$T/work/stray"
expect 1 "verify: untracked file fails" verify-build.sh
rm "$T/work/stray"
set_meta "feature.verify_command=echo boom >&2; exit 3"
expect 1 "verify: red command fails" verify-build.sh
expect_meta feature.verify.exit_code 3 "verify: exit code recorded"

# --- conflict-resolved (git) --------------------------------------------------
# The PR's branch is pushed; then main moves on.
reset_state; make_repo; set_meta feature.vcs=git; set_meta "feature.verify_command=true"
commit_work; git -C "$T/work" push -q push feature/1-x
git -C "$T/rig" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat: main moves"
git -C "$T/rig" push -q origin main
expect 1 "conflict: a branch without the base's tip fails" conflict-resolved.sh
git -C "$T/work" fetch -q origin
OLD=$(git -C "$T/work" rev-parse HEAD)
git -C "$T/work" -c user.email=t@t -c user.name=t merge -q --no-edit origin/main
git -C "$T/work" push -q push feature/1-x
expect 1 "conflict: a merge commit instead of a rebase fails" conflict-resolved.sh
git -C "$T/work" reset -q --hard "$OLD"
git -C "$T/work" -c user.email=t@t -c user.name=t rebase -q origin/main
expect 1 "conflict: a rebase not pushed yet fails" conflict-resolved.sh
git -C "$T/work" push -q --force-with-lease push feature/1-x
expect 0 "conflict: rebased, pushed and green passes" conflict-resolved.sh
set_meta "feature.verify_command=exit 4"
expect 1 "conflict: a red verify at the tip fails" conflict-resolved.sh

# --- verify each commit (git) -------------------------------------------------
gcommit() { # gcommit <file> <message>: add a file and commit it
  echo "$1" >"$T/work/$1"; git -C "$T/work" add "$1"
  git -C "$T/work" -c user.email=t@t -c user.name=t commit -q -m "$2"
}
on_branch() { [ "$(git -C "$T/work" symbolic-ref -q --short HEAD)" = feature/1-x ] && [ -z "$(git -C "$T/work" status --porcelain)" ] && echo yes || echo no; }
reset_state; make_repo; set_meta feature.vcs=git
gcommit a "feat: a"; C1=$(git -C "$T/work" rev-parse HEAD)
gcommit b "feat: b"
set_meta "feature.verify_command=test -f a"
FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "each commit: every commit passes" verify-build.sh
check_eq() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok   $1"; else FAILED=$((FAILED + 1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
check_eq "each commit: back on the branch, clean" "$(on_branch)" yes
set_meta "feature.verify_command=test -f b"
expect 0 "each commit: off by default, only the tip is built" verify-build.sh
FEATURE_VERIFY_EACH_COMMIT=1 expect 1 "each commit: an earlier commit that does not build fails" verify-build.sh
expect_meta feature.verify.failed_commit "$C1" "each commit: the failing commit is recorded"
expect_meta feature.verify.status fail "each commit: status recorded as fail"
check_eq "each commit: back on the branch after a failure" "$(on_branch)" yes
set_meta "feature.verify_command=echo junk >junk; test -f a"
FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "each commit: build output is cleaned up" verify-build.sh
rm -f "$T/work/junk"
check_eq "each commit: no build output left behind" "$(on_branch)" yes
# A check killed while it had an earlier commit checked out.
git -C "$T/work" checkout -q --detach "$C1"
printf 'tip=%s\n' "$(git -C "$T/work" rev-parse feature/1-x)" >"$T/run/verify-probe.state"
set_meta "feature.verify_command=test -f a"
FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "each commit: an interrupted check is recovered" verify-build.sh
check_eq "each commit: recovery returns to the branch" "$(on_branch)" yes
check_eq "each commit: recovery clears its state" "$([ -e "$T/run/verify-probe.state" ] && echo left || echo gone)" gone

# A commit that changes only the run's ADR builds like its parent; it is
# skipped. One that changes anything else besides is not.
reset_state; make_repo; set_meta feature.vcs=git
mkdir -p "$T/work/docs/adr"; gcommit docs/adr/0001-x.md "docs(adr): x"; CADR=$(git -C "$T/work" rev-parse HEAD)
gcommit a "feat: a"
set_meta feature.adr.repo_path=docs/adr/0001-x.md
set_meta "feature.verify_command=test -f a"
FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "each commit: a commit that changes only the ADR is skipped" verify-build.sh
check_eq "each commit: the skip is reported" "$(FEATURE_VERIFY_EACH_COMMIT=1 "$CHECKS/verify-build.sh" 2>/dev/null | grep -c '1 that change only the ADR skipped')" 1
set_meta feature.adr.repo_path=docs/adr/0002-other.md
FEATURE_VERIFY_EACH_COMMIT=1 expect 1 "each commit: another run's ADR is not skipped" verify-build.sh
expect_meta feature.verify.failed_commit "$CADR" "each commit: so that commit is verified"
set_meta feature.adr.repo_path=docs/adr/0001-x.md
git -C "$T/work" reset -q --hard "$CADR~1"; mkdir -p "$T/work/docs/adr"
echo x >"$T/work/docs/adr/0001-x.md"; echo y >"$T/work/z"; git -C "$T/work" add -A
git -C "$T/work" -c user.email=t@t -c user.name=t commit -q -m "docs(adr): x, and z"; gcommit a "feat: a"
FEATURE_VERIFY_EACH_COMMIT=1 expect 1 "each commit: a commit with the ADR and more is verified" verify-build.sh

# Each verify run has its own limit, and says so when it runs past it.
set_meta "feature.verify_command=sleep 5"
check_eq "timeout: the tip's verify run is cut off, and says why" \
  "$(FEATURE_VERIFY_TIMEOUT=1 "$CHECKS/verify-build.sh" 2>&1 >/dev/null | grep -c 'did not finish within 1s (FEATURE_VERIFY_TIMEOUT) at the tip')" 1
set_meta "feature.verify_command=test -f a || sleep 5"
check_eq "timeout: an earlier commit's run is cut off, and names the commit" \
  "$(FEATURE_VERIFY_TIMEOUT=1 FEATURE_VERIFY_EACH_COMMIT=1 "$CHECKS/verify-build.sh" 2>&1 >/dev/null | grep -c "at commit .* did not finish within 1s")" 1
check_eq "timeout: back on the branch after it" "$(on_branch)" yes

# --- code-review-approved (git) ---------------------------------------------
set_meta "feature.verify_command=true"
for l in correctness design tests security; do review "$T/run/code-review/attempt-1/$l.md" approved "None"; done
review "$T/run/code-review/attempt-1/correctness.md" changes_required "- [blocker] crashes on empty input"
expect 1 "code review: blocker requires changes" code-review-approved.sh
expect_meta feature.code_review.verdict changes_required "code review: verdict recorded"
for l in correctness design tests security; do review "$T/run/code-review/attempt-2/$l.md" approved "None"; done
expect 0 "code review: clean round + green build passes" code-review-approved.sh
set_meta "feature.verify_command=false"
expect 1 "code review: clean round but red build fails" code-review-approved.sh

# --- jj workspace ---------------------------------------------------------------
if command -v jj >/dev/null 2>&1; then
  reset_state; make_repo
  rm -rf "$T/work"; git -C "$T/rig" worktree prune
  jj() { command jj --config user.name=t --config user.email=t@t "$@"; }
  ( cd "$T/rig" && jj git init --colocate >/dev/null 2>&1 )
  mkdir -p "$T/rig/worktrees"; echo 'worktrees/' >>"$T/rig/.git/info/exclude"
  JW="$T/rig/worktrees/feature-1"
  jj -R "$T/rig" workspace add --colocate --name feature-1 -r main@origin "$JW" >/dev/null 2>&1
  set_meta feature.vcs=jj
  set_meta "feature.work_dir=$JW"
  set_meta "feature.verify_command=true"
  expect 0 "jj: workspace ready" workspace-ready.sh
  set_meta "feature.work_dir=$T/rig/worktrees"
  expect 1 "jj: a directory that is not a workspace root fails" workspace-ready.sh
  set_meta "feature.work_dir=$JW"
  expect 1 "jj: nothing committed fails" verify-build.sh
  echo hi >"$JW/a.txt"
  expect 1 "jj: uncommitted file in @ fails" verify-build.sh
  jj -R "$JW" commit -m "feat: a" >/dev/null 2>&1
  expect 1 "jj: bookmark not set fails" verify-build.sh
  jj -R "$JW" bookmark set feature/1-x -r @- >/dev/null 2>&1
  expect 0 "jj: committed + bookmarked + green passes" verify-build.sh
  expect_meta feature.verify.head "$(jj -R "$JW" log --no-graph -r @- -T commit_id 2>/dev/null)" "jj: verified commit is @-"
  echo again >"$JW/b.txt"; jj -R "$JW" commit -m "feat: b" >/dev/null 2>&1
  expect 1 "jj: bookmark left behind fails" verify-build.sh

  # verify each commit (jj)
  jj -R "$JW" bookmark set feature/1-x -r @- >/dev/null 2>&1
  J1=$(jj -R "$JW" log --no-graph -r @-- -T commit_id 2>/dev/null)
  JTIP=$(jj -R "$JW" log --no-graph -r @- -T commit_id 2>/dev/null)
  jj_tidy() { # @ is empty on the tip, and no throwaway change is left
    local at tip probes
    at=$(jj -R "$JW" log --no-graph -r @ -T 'empty' 2>/dev/null)
    tip=$(jj -R "$JW" log --no-graph -r @- -T commit_id 2>/dev/null)
    probes=$(jj -R "$JW" log --no-graph -r 'description(substring:"feature-check")' -T 'change_id' 2>/dev/null)
    [ "$at:$tip:$probes" = "true:$JTIP:" ] && echo yes || echo "no ($at:${tip:0:8}:$probes)"
  }
  set_meta "feature.verify_command=test -f a.txt"
  FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "jj each commit: every commit passes" verify-build.sh
  check_eq "jj each commit: back on the tip, nothing left over" "$(jj_tidy)" yes
  set_meta "feature.verify_command=test -f b.txt"
  FEATURE_VERIFY_EACH_COMMIT=1 expect 1 "jj each commit: an earlier commit that does not build fails" verify-build.sh
  expect_meta feature.verify.failed_commit "$J1" "jj each commit: the failing commit is recorded"
  check_eq "jj each commit: back on the tip after a failure" "$(jj_tidy)" yes
  set_meta "feature.verify_command=echo junk >junk.txt; test -f a.txt"
  FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "jj each commit: build output is discarded" verify-build.sh
  check_eq "jj each commit: no build output left in @" "$(jj_tidy)" yes
  # A check killed while it had an earlier commit checked out.
  jj -R "$JW" new "$J1" -m "feature-check: verifying x" >/dev/null 2>&1
  printf 'tip=%s\nprobe=%s\n' "$JTIP" "$(jj -R "$JW" log --no-graph -r @ -T change_id 2>/dev/null)" >"$T/run/verify-probe.state"
  set_meta "feature.verify_command=test -f a.txt"
  FEATURE_VERIFY_EACH_COMMIT=1 expect 0 "jj each commit: an interrupted check is recovered" verify-build.sh
  check_eq "jj each commit: recovery returns to the tip" "$(jj_tidy)" yes
  unset -f jj
else
  echo "skip jj tests: jj is not installed"
fi

# --- infrastructure outcome --------------------------------------------------
# --- bugfix: intake verdicts -------------------------------------------------------
reset_state
set_meta feature.vcs=git; set_meta "feature.run_dir=$T/run"; set_meta "feature.intake.path=$T/run/intake.md"
printf '## Verdict\nnot_a_bug\n## Summary\n## Acceptance criteria\n1. x\n## Open questions\nNone\n' >"$T/run/intake.md"
set_meta feature.intake.verdict=not_a_bug
expect 0 "bugfix intake: not_a_bug is a known verdict" intake-recorded.sh
set_meta feature.intake.verdict=already_fixed
expect 0 "bugfix intake: already_fixed is a known verdict" intake-recorded.sh

# --- bugfix: plan ---------------------------------------------------------------------
reset_state; set_meta "feature.plan_path=$T/run/plan.md"
printf '%s\n' "## Bug" "## Root cause" "## Classification" "## Fix" "## Alternatives considered" \
  "## Test plan" "## Security considerations" "## Risks and rollback" "## Out of scope" >"$T/run/plan.md"
expect 1 "bugfix plan: no classification fails" bugfix-plan-ready.sh
set_meta feature.fix.classification=big
expect 1 "bugfix plan: an unknown classification fails" bugfix-plan-ready.sh
set_meta feature.fix.classification=minimal
expect 0 "bugfix plan: every section and a classification passes" bugfix-plan-ready.sh
sed -i.bak '/## Root cause/d' "$T/run/plan.md"
expect 1 "bugfix plan: a missing root cause fails" bugfix-plan-ready.sh

# --- bugfix: reproduce, then fix (git) ------------------------------------------------
# The bug: status.txt does not say "fixed". The reproduction exits 1 while
# that is so, 0 once it is fixed.
reset_state; make_repo; set_meta feature.vcs=git; set_meta "feature.verify_command=true"
mkdir -p "$T/run/repro"
printf 'grep -q fixed status.txt 2>/dev/null && exit 0\nexit 1\n' >"$T/run/repro/repro.sh"
printf '## Steps\n## Expected\n## Actual\n## Script\n' >"$T/run/reproduction.md"
set_meta "feature.repro.path=$T/run/repro/repro.sh"
expect 1 "reproduce: no notes fails" repro-confirmed.sh
set_meta "feature.repro.notes_path=$T/run/reproduction.md"
echo fixed >"$T/work/status.txt"
expect 1 "reproduce: a changed clone fails" repro-confirmed.sh
rm "$T/work/status.txt"
gcommit other "feat: other"
expect 1 "reproduce: a clone off the base fails" repro-confirmed.sh
git -C "$T/work" checkout -q --detach origin/main
expect 0 "reproduce: the bug shows on the base (detached at origin/base)" repro-confirmed.sh
git -C "$T/work" checkout -q feature/1-x; git -C "$T/work" reset -q --hard origin/main
expect 0 "reproduce: the bug shows on the base (on the fresh branch)" repro-confirmed.sh
expect_meta feature.repro.last_exit 1 "reproduce: exit recorded"
SUM=$(get_meta feature.repro.sha256)
if [ -n "$SUM" ]; then PASS=$((PASS + 1)); echo "ok   reproduce: the reproduction's hash is recorded"
else FAILED=$((FAILED + 1)); echo "FAIL reproduce: no hash recorded"; fi
printf 'exit 0\n' >"$T/run/repro/other.sh"; set_meta "feature.repro.path=$T/run/repro/other.sh"
expect 1 "reproduce: a script that passes on the base fails" repro-confirmed.sh
printf 'exit 3\n' >"$T/run/repro/other.sh"
expect 1 "reproduce: a broken script fails" repro-confirmed.sh
rm "$T/run/repro/other.sh"; set_meta "feature.repro.path=$T/work/repro.sh"
echo 'exit 1' >"$T/work/repro.sh"
expect 1 "reproduce: a script inside the clone fails" repro-confirmed.sh
rm "$T/work/repro.sh"; set_meta "feature.repro.path=$T/run/repro/repro.sh"; set_meta "feature.repro.sha256=$SUM"

gcommit README "docs: unrelated"
expect 1 "fix: the bug still reproducing fails" verify-fix.sh
expect_meta feature.repro.last_exit 1 "fix: the failed reproduction is recorded"
git -C "$T/work" reset -q --hard origin/main
echo fixed >"$T/work/status.txt"; git -C "$T/work" add status.txt
git -C "$T/work" -c user.email=t@t -c user.name=t commit -q -m "fix: say fixed"
expect 0 "fix: verified, and the bug no longer reproduces" verify-fix.sh
expect_meta feature.repro.last_exit 0 "fix: the passing reproduction is recorded"
printf 'exit 0\n' >"$T/run/repro/repro.sh"; set_meta "feature.repro.sha256="
FEATURE_REPRO_SHA256=$SUM expect 1 "fix: an edited reproduction fails against the lead's hash" verify-fix.sh
printf 'grep -q fixed status.txt 2>/dev/null && exit 0\nexit 1\n' >"$T/run/repro/repro.sh"
FEATURE_REPRO_SHA256=$SUM expect 0 "fix: the restored reproduction passes again" verify-fix.sh
echo junk >"$T/run/repro/extra.txt"
FEATURE_REPRO_SHA256=$SUM expect 1 "fix: a file added to the reproduction fails" verify-fix.sh
rm "$T/run/repro/extra.txt"
EXPECT_ENV=(FEATURE_REPRO_SHA256=); set_meta "feature.repro.sha256="
expect 1 "fix: no confirmed reproduction fails" verify-fix.sh
EXPECT_ENV=()

# --- bugfix: review rounds use the bugfix lanes -----------------------------------------
reset_state; set_meta "feature.run_dir=$T/run"; set_meta "feature.plan_path=$T/run/plan.md"
echo plan >"$T/run/plan.md"
mkdir -p "$T/run/design-review/attempt-1"
for l in rootcause testing security; do printf '## Verdict\napprove\n## Findings\n- [minor] nit\n' >"$T/run/design-review/attempt-1/$l.md"; done
FEATURE_ATTEMPT=1 expect 0 "bugfix design review: rootcause, testing, security approve" bugfix-design-review-approved.sh
printf '## Verdict\niterate\n## Findings\n- [major] treats the symptom\n' >"$T/run/design-review/attempt-1/rootcause.md"
FEATURE_ATTEMPT=1 expect 1 "bugfix design review: a major root-cause finding blocks" bugfix-design-review-approved.sh

# --- ADR: plan, publish, revise, and the approved ADR is frozen -----------------------
adr_doc() { printf '# 1. X\nStatus: Accepted\n## Context\n## Decision\n## Alternatives\n## Consequences\n%s\n' "${1:-}" >"$T/run/adr.md"; }
reset_state; make_repo; set_meta feature.vcs=git; set_meta "feature.verify_command=true"
set_meta "feature.plan_path=$T/run/plan.md"
printf '%s\n' "## Problem" "## Acceptance criteria" "## Approach" "## Changes" "## Alternatives considered" \
  "## Test plan" "## Security considerations" "## Risks and rollback" "## Out of scope" >"$T/run/plan.md"
expect 0 "adr plan: no ADR needed when review is off" plan-ready.sh
EXPECT_ENV=(FEATURE_ADR_REVIEW=always)
expect 1 "adr plan: review on, no ADR fails" plan-ready.sh
adr_doc; set_meta "feature.adr_path=$T/run/adr.md"
expect 1 "adr plan: no repository path fails" plan-ready.sh
set_meta "feature.adr.repo_path=../escape.md"
expect 1 "adr plan: a path outside the repository fails" plan-ready.sh
set_meta "feature.adr.repo_path=docs/adr/0001-x.md"
expect 0 "adr plan: an ADR with every section passes" plan-ready.sh
printf '# 1. X\n## Context\n' >"$T/run/adr.md"
expect 1 "adr plan: an ADR missing sections fails" plan-ready.sh
EXPECT_ENV=()

adr_doc
expect 1 "adr publish: not in the clone fails" adr-published.sh
mkdir -p "$T/work/docs/adr"; adr_doc "edited"; cp "$T/run/adr.md" "$T/work/docs/adr/0001-x.md"; adr_doc
expect 1 "adr publish: a copy that differs from the reviewed ADR fails" adr-published.sh
cp "$T/run/adr.md" "$T/work/docs/adr/0001-x.md"
expect 1 "adr publish: uncommitted fails" adr-published.sh
git -C "$T/work" add docs; git -C "$T/work" -c user.email=t@t -c user.name=t commit -q -m "docs(adr): x"
expect 1 "adr publish: not pushed fails" adr-published.sh
git -C "$T/work" push -q origin feature/1-x 2>/dev/null
expect 1 "adr publish: pushed to origin, not the push remote, fails" adr-published.sh
git -C "$T/work" push -q -u push feature/1-x 2>/dev/null
expect 1 "adr publish: no PR fails" adr-published.sh
set_meta feature.pr_url=https://github.com/acme/widget/pull/9
expect 0 "adr publish: committed, pushed, in a PR passes" adr-published.sh
ASUM=$(get_meta feature.adr.sha256)
if [ "$ASUM" = "$(shasum -a 256 "$T/work/docs/adr/0001-x.md" | cut -d' ' -f1)" ]; then PASS=$((PASS + 1)); echo "ok   adr publish: the ADR's hash is recorded"
else FAILED=$((FAILED + 1)); echo "FAIL adr publish: hash '$ASUM'"; fi

mkdir -p "$T/run/adr-review/round-1"
printf '## Review 5\n## Comment 7001\n' >"$T/run/adr-review/round-1/feedback.md"
printf 'review 5\nreview-comment 7001\ncomment 601\n' >"$T/run/adr-review/round-1/ids.txt"
expect 1 "adr revise: no round recorded fails" adr-revised.sh
set_meta feature.adr.round=1
expect 1 "adr revise: no response fails" adr-revised.sh
printf '## review 5\nok\n## review-comment 7001\nok\n' >"$T/run/adr-review/round-1/response.md"
expect 1 "adr revise: an unanswered comment fails" adr-revised.sh
printf '## comment 601\nok\n' >>"$T/run/adr-review/round-1/response.md"
expect 0 "adr revise: every item answered passes" adr-revised.sh

gcommit code "feat: code"
FEATURE_ADR_SHA256=$ASUM expect 0 "adr frozen: build passes with the approved ADR" verify-build.sh
echo "- sneaky" >>"$T/work/docs/adr/0001-x.md"; git -C "$T/work" -c user.email=t@t -c user.name=t commit -q -am "docs: tweak"
FEATURE_ADR_SHA256=$ASUM expect 1 "adr frozen: an ADR changed after approval fails" verify-build.sh
expect 0 "adr frozen: no approval on record, no check" verify-build.sh

rm -f "$T/run/run.json"
expect 1 "state: no run.json fails (intake creates it)" intake-recorded.sh
echo '{' >"$T/run/run.json"
expect 1 "state: unreadable run.json fails" intake-recorded.sh
reset_state
set_meta feature.intake.verdict=ready_to_build; set_meta feature.vcs=git
set_meta "feature.run_dir=$T/run"; set_meta "feature.intake.path=$T/run/intake.md"
printf '## Verdict\nready_to_build\n## Summary\n## Acceptance criteria\n1. x\n## Open questions\nNone\n' >"$T/run/intake.md"
chmod a-w "$T/run"
[ -w "$T/run" ] || expect 75 "infra: run.json that cannot be written exits 75" intake-recorded.sh
chmod u+w "$T/run"

echo
echo "$PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
