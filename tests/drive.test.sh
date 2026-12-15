#!/usr/bin/env bash
# Offline tests for the run driver (lib/drive.sh, run as `factory drive`).
#
# A stub `discobox` keeps each "box" as a directory: a real git clone of a
# throwaway origin, a home with the run directory, its tags and its state.
# `exec` runs the command there. `send` + `send-key Enter` hands the text to
# a scripted agent (fake-agent below) that does each phase the way the
# worker skill says, so the real check scripts judge real files. Stub
# `claude` plays the headless reviewer lanes, stub `curl` plays Jev, stub
# `gh` records label changes. Run: bash tests/drive.test.sh

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FACTORY="$HERE/../bin/factory"
RS="$HERE/../worker-skills/feature-from-issue/run-state"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/boxes"

# --- a throwaway origin ----------------------------------------------------------
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/seed" 2>/dev/null
git -C "$T/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "chore: base"
git -C "$T/seed" push -q origin main

# --- stub discobox ---------------------------------------------------------------
cat >"$T/bin/discobox" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
B="$STUB_BOXES"
echo "$*" >>"$B/calls.log"
box() { printf '%s/%s' "$B" "$1"; }
cmd=$1; shift
case $cmd in
  run)
    n=$(( $(ls -1d "$B"/sbx_* 2>/dev/null | wc -l) + 1 )); id="sbx_$n"; d=$(box "$id")
    mkdir -p "$d/home"; : >"$d/tags"; : >"$d/env"; echo running >"$d/status"
    [ -f "$B/next-stuck-on" ] && mv "$B/next-stuck-on" "$d/stuck-on"   # staged by a test
    while [ $# -gt 1 ]; do
      case $1 in
        --tag) echo "$2" >>"$d/tags"; shift 2 ;;
        -e) echo "$2" >>"$d/env"; shift 2 ;;
        --bind) echo "$2" >>"$d/binds"; shift 2 ;;
        -d) shift ;;
        *) shift 2 ;;
      esac
    done
    git clone -q "$STUB_ORIGIN" "$d/src" 2>/dev/null
    git -C "$d/src" config user.email t@t; git -C "$d/src" config user.name t
    # STUB_RUN_TABLE=1: print a table, not JSON, so the box must be found
    # by its tag.
    if [ "${STUB_RUN_TABLE:-0}" = 1 ]; then echo "ID $id created"; else printf '{"id":"%s","name":"x"}\n' "$id"; fi ;;
  rename) printf '%s' "$2" >"$(box "$1")/name" ;;
  ls)
    # Like discobox, archived boxes are listed too, until purged.
    want=() mine=0 json=0; while [ $# -gt 0 ]; do [ "$1" = --tag ] && want+=("$2"); [ "$1" = --parent ] && mine=1; [ "$1" = json ] && json=1; shift; done
    for d in "$B"/sbx_*; do
      [ -d "$d" ] || continue
      [ "$mine" = 1 ] && [ -f "$d/orphan" ] && continue   # an earlier lead's box
      ok=1; for t in ${want[@]+"${want[@]}"}; do grep -qx -- "$t" "$d/tags" || { case $t in *=*) ok=0 ;; *) grep -q "^$t\(=\|$\)" "$d/tags" || ok=0 ;; esac; }; done
      [ "$ok" = 1 ] || continue
      if [ "$json" = 1 ]; then jq -n --arg id "${d##*/}" --arg s "$(cat "$d/status")" '{id: $id, runtime: {state: $s}}'
      else basename "$d"; fi
    done | if [ "$json" = 1 ]; then jq -s '{sandboxes: (if length == 0 then null else . end)}'; else cat; fi
    exit 0 ;;
  start) echo running >"$(box "$1")/status" ;;
  adopt) [ "${STUB_ADOPT:-approve}" = approve ] || exit 1; rm -f "$(box "$1")/orphan" ;;
  secret) [ "$1" = bind ] || exit 2; shift; s=$1 b=$2; shift 2; echo "$s $*" >>"$(box "$b")/rebinds" ;;
  stop) echo stopped >"$(box "$1")/status" ;;
  rm) echo archived >"$(box "$1")/status" ;;
  tag) d=$(box "$1"); shift; for kv in "$@"; do grep -v "^${kv%%=*}=" "$d/tags" >"$d/tags.tmp"; mv "$d/tags.tmp" "$d/tags"; echo "$kv" >>"$d/tags"; done ;;
  capture) echo "(screen of $1)" ;;
  exec)
    d=$(box "$1"); shift; [ "$1" = -- ] && shift
    # A login shell would reload the real PATH (and a real claude); the
    # stubs must stay first.
    [ "${1:-}" = bash ] && [ "${2:-}" = -lc ] && set -- bash -c "${@:3}"
    ( cd "$d/src" && set -a && . "$d/env" && set +a && unset CLAUDE_CONFIG_DIR && HOME="$d/home" "$@" ) ;;
  send) printf '%s' "$2" >"$(box "$1")/last"; echo "$2" >>"$(box "$1")/inbox" ;;
  send-key)
    case $2 in
      Enter) fake-agent "$1" "$(cat "$(box "$1")/last")" ;;
      Escape) rm -f "$(box "$1")/stuck" ;;   # the question is dismissed
    esac ;;
  wait)
    d=$(box "$1"); n=$(( $(cat "$d/waits" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$d/waits"
    # block-on holds a phase: the first wait after that phase is typed in
    # reports a question for a person, once.
    if [ -f "$d/block-on" ] && grep -q "phase \`$(cat "$d/block-on")\`" "$d/last" 2>/dev/null; then
      rm "$d/block-on"; echo "blocked:question r$n"; exit 0
    fi
    # stuck-on: the same, but the person takes a while: waits with --for
    # time out, and the third wait without one sees the answer.
    if [ -f "$d/stuck-on" ] && grep -q "phase \`$(cat "$d/stuck-on")\`" "$d/last" 2>/dev/null; then
      rm "$d/stuck-on"; touch "$d/stuck"; echo "blocked:question r$n"; exit 0
    fi
    if [ -f "$d/stuck" ]; then
      case " $* " in *" --for "*) echo "timed out" >&2; exit 124 ;; esac
      s=$(( $(cat "$d/stuck-waits" 2>/dev/null || echo 0) + 1 )); echo "$s" >"$d/stuck-waits"
      [ "$s" -ge 3 ] && { rm "$d/stuck"; echo "finished r$n"; exit 0; }
      echo "blocked:question r$n"; exit 0
    fi
    echo "finished r$n" ;;
  *) echo "stub discobox: unsupported: $cmd $*" >&2; exit 2 ;;
esac
EOF

# --- the scripted agent ------------------------------------------------------------
# fake-agent <box> <message>: do the phase the message names. STUB_SCENARIO
# picks the intake verdict; the plan phase hits a usage limit once.
cat >"$T/bin/fake-agent" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
d="$STUB_BOXES/$1"; msg=$2
export HOME="$d/home"; set -a; . "$d/env"; set +a
WORK="$d/src"; RUN_DIR="$HOME/feature-run"
tr="$HOME/.claude/projects/-work/session.jsonl"; mkdir -p "$(dirname "$tr")"
say() { jq -nc --arg t "$1" --argjson e "$2" '{type:"assistant", timestamp:"2026-12-01T10:00:00.000Z", isApiErrorMessage:$e, message:{content:[{type:"text", text:$t}]}}' >>"$tr"; }
if [[ "$msg" == "Your usage limit has reset"* ]]; then phase=$(cat "$d/pending"); attempt=1
elif [[ "$msg" =~ phase\ \`([a-z-]+)\`(\ \(attempt\ ([0-9]+))? ]]; then phase=${BASH_REMATCH[1]}; attempt=${BASH_REMATCH[3]:-1}
else say "?" false; exit 0; fi
echo "$phase:$attempt" >>"$d/phases"
cd "$WORK"
case $phase in
  intake)
    "$STUB_RS" init
    v=${STUB_SCENARIO:-ready_to_build}
    printf '## Verdict\n%s\n## Summary\nx\n## Acceptance criteria\n1. x\n## Open questions\n%s\n' "$v" \
      "$([ "$v" = needs_info ] && echo '- BLOCKING: which format?' || echo None)" >"$RUN_DIR/intake.md"
    "$STUB_RS" set feature.vcs=git "feature.run_dir=$RUN_DIR" "feature.issue_url=$FEATURE_ISSUE_URL" \
      feature.repo=acme/widget feature.issue_number=1 "feature.intake.verdict=$v" \
      "feature.intake.path=$RUN_DIR/intake.md" "feature.pr_mode=$FEATURE_PR_MODE"
    [ "$v" = needs_info ] && "$STUB_RS" set "feature.stop_reason=intake:needs_info: which format?"
    "$STUB_RS" set feature.step.intake=pass ;;
  workspace)
    if [ "${STUB_NEEDS_HUMAN:-}" = workspace ]; then
      "$STUB_RS" set "feature.needs_human=Should exports be CSV or JSON?" \
        "feature.stop_reason=needs-human: export format" feature.step.workspace=fail
      say "stopping for a person" false; exit 0
    fi
    git checkout -q -b feature/1-x origin/main 2>/dev/null || git checkout -q feature/1-x
    git remote add push "$STUB_ORIGIN" 2>/dev/null || true
    "$STUB_RS" set feature.base_branch=main feature.branch=feature/1-x "feature.work_dir=$WORK" \
      "feature.push_repo=${FEATURE_PUSH_REPO:-acme/widget}" \
      "feature.verify_command=${STUB_VERIFY:-test -f feature.txt}" feature.conventions=none feature.step.workspace=pass ;;
  plan)
    if [ ! -f "$d/limited" ]; then
      touch "$d/limited"; echo plan >"$d/pending"
      say "You've hit your limit · resets 3pm (UTC)" true; exit 0
    fi
    if [ "$FEATURE_WORKFLOW" = bugfix ]; then
      printf '%s\n' "## Bug" "## Root cause" "## Classification" "## Fix" "## Alternatives considered" \
        "## Test plan" "## Security considerations" "## Risks and rollback" "## Out of scope" >"$RUN_DIR/plan.md"
      "$STUB_RS" set feature.fix.classification=minimal
    else
      printf '%s\n' "## Problem" "## Acceptance criteria" "## Approach" "## Changes" "## Alternatives considered" \
        "## Test plan" "## Security considerations" "## Risks and rollback" "## Out of scope" >"$RUN_DIR/plan.md"
    fi
    if [ "${FEATURE_ADR_REVIEW:-never}" = always ]; then
      printf '# 1. X\nStatus: Accepted\n## Context\n## Decision\n## Alternatives\n## Consequences\n' >"$RUN_DIR/adr.md"
      "$STUB_RS" set "feature.adr_path=$RUN_DIR/adr.md" feature.adr.repo_path=docs/adr/0001-x.md
    fi
    "$STUB_RS" set "feature.plan_path=$RUN_DIR/plan.md" feature.step.plan=pass ;;
  adr-publish)
    rel=$("$STUB_RS" get feature.adr.repo_path); mkdir -p "$(dirname "$rel")"; cp "$RUN_DIR/adr.md" "$rel"
    git add "$rel"; git commit -q -m "docs(adr): x" >/dev/null 2>&1
    git push -q -u push feature/1-x 2>/dev/null
    "$STUB_RS" set feature.pr_url=https://github.com/acme/widget/pull/9 feature.step.adr-publish=pass ;;
  adr-revise)
    r=$("$STUB_RS" get feature.adr.round); rd="$RUN_DIR/adr-review/round-$r"
    echo "- revised in round $r" >>"$RUN_DIR/adr.md"
    while read -r kind id; do printf '## %s %s\nDone.\n' "$kind" "$id"; done <"$rd/ids.txt" >"$rd/response.md"
    "$STUB_RS" set feature.step.adr-revise=pass ;;
  reproduce)
    # The bug: feature.txt is missing. Attempt 1 writes a reproduction that
    # does not show it; attempt 2 reads the feedback and gets it right.
    mkdir -p "$RUN_DIR/repro"
    if [ "$attempt" -ge 2 ]; then
      [ -s "$RUN_DIR/feedback/reproduce-1.txt" ] && touch "$d/read-repro-feedback"
      printf 'test -f feature.txt && exit 0\nexit 1\n' >"$RUN_DIR/repro/repro.sh"
    else
      printf 'exit 0\n' >"$RUN_DIR/repro/repro.sh"
    fi
    printf '## Steps\n## Expected\n## Actual\n## Script\n' >"$RUN_DIR/reproduction.md"
    "$STUB_RS" set "feature.repro.path=$RUN_DIR/repro/repro.sh" \
      "feature.repro.notes_path=$RUN_DIR/reproduction.md" feature.step.reproduce=pass ;;
  design-revise) echo "synthesis $attempt" >"$RUN_DIR/design-review/attempt-$attempt/synthesis.md"; "$STUB_RS" set feature.step.design-revise=pass ;;
  implement|fix)
    # Attempt 1 forgets to commit; attempt 2 reads the feedback and does.
    # STUB_TAMPER=1: the fix's attempt 1 commits, but also rewrites the
    # frozen reproduction to pass; attempt 2 puts it back.
    if [ "$phase" = fix ] && [ "${STUB_TAMPER:-0}" = 1 ]; then
      if [ "$attempt" = 1 ]; then cp "$RUN_DIR/repro/repro.sh" "$d/repro.orig"; printf 'exit 0\n' >"$RUN_DIR/repro/repro.sh"
      else cp "$d/repro.orig" "$RUN_DIR/repro/repro.sh"; fi
    fi
    if [ "$attempt" -ge 2 ] || [ "${STUB_TAMPER:-0}" = 1 ]; then
      [ -s "$RUN_DIR/feedback/implement-1.txt" ] && touch "$d/read-feedback"
      echo x >feature.txt; git add feature.txt; git commit -q -m "feat: add feature"
    fi
    "$STUB_RS" set "feature.step.$phase=pass" ;;
  code-fix) "$STUB_RS" set feature.step.code-fix=pass ;;
  resolve)
    # The PR's branch, with main merged in, verified and pushed.
    "$STUB_RS" get feature.pr_url >"$d/pr-seen"
    git remote add push "$STUB_ORIGIN" 2>/dev/null || true
    git fetch -q origin; git checkout -q -B feature/20-c origin/main
    echo c >c.txt; git add c.txt; git commit -q -m "feat: c"; git push -q push feature/20-c
    "$STUB_RS" set "feature.run_dir=$RUN_DIR" feature.vcs=git feature.base_branch=main feature.branch=feature/20-c \
      feature.push_repo=acme/widget "feature.work_dir=$WORK" feature.verify_command=true feature.step.resolve=pass ;;
  address)
    # A new commit on the pushed branch, and an answer for every item.
    fb="$RUN_DIR/pr-review/$("$STUB_RS" get feature.review.run)"; cp "$fb/feedback.md" "$d/review-seen"
    git checkout -q feature/1-x; echo y >>feature.txt; git commit -qam "fix: address review"
    while read -r kind id; do printf '## %s %s\nDone.\n' "$kind" "$id"; done <"$fb/ids.txt" >"$fb/response.md"
    "$STUB_RS" set feature.step.address=pass ;;
  respond) git push -q -f push feature/1-x 2>/dev/null; "$STUB_RS" set feature.step.respond=pass ;;
  publish) "$STUB_RS" set feature.pr_url=https://github.com/acme/widget/pull/9 feature.step.publish=pass ;;
  report) echo "report" >"$RUN_DIR/report.md"; "$STUB_RS" set "feature.report_path=$RUN_DIR/report.md" feature.step.report=pass ;;
esac
say "phase $phase done" false
EOF

# --- stub claude: reviewer lanes (and the judge fallback) --------------------------
cat >"$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
prompt=$(cat)
case " $* " in *" --json-schema "*) printf '{"structured_output":{"answer":false},"is_error":false}'; exit 0 ;; esac
[[ "$prompt" =~ \<feature\.run_dir\>/([a-z-]+)/attempt-\<A\>/([a-z]+)\.md ]] || { echo '{"is_error":true,"result":"no lane"}'; exit 1; }
phase=${BASH_REMATCH[1]} lane=${BASH_REMATCH[2]}
[[ "$prompt" =~ A\ \(the\ attempt\ number\)\ is\ ([0-9]+) ]]; a=${BASH_REMATCH[1]}
run_dir=$(jq -r '.["feature.run_dir"]' "$HOME/feature-run/run.json")
f="$run_dir/$phase/attempt-$a/$lane.md"; mkdir -p "$(dirname "$f")"
finding="- [minor] nit"
[ "$phase" = design-review ] && [ "$a" = 1 ] && [ "$lane" = security ] && finding="- [major] no authz on the new endpoint"
printf '## Verdict\n%s\n## Findings\n%s\n## Required changes\nNone\n' \
  "$([ "$finding" = "- [minor] nit" ] && echo approve || echo iterate)" "$finding" >"$f"
echo '{"type":"result","is_error":false,"result":"written"}'
EOF

# --- stub Jev (curl), timeout, gh ---------------------------------------------------
cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
body=$(cat)
p=0.05; case "$body" in *'[blocker]'*|*'[major]'*|*BLOCKING*) p=0.95 ;; esac
printf '{"answers":{"q":{"type":"noul","noul":%s}}}' "$p"
EOF
printf '#!/usr/bin/env bash\nwhile [ "${1#-}" != "$1" ]; do shift; done; shift\nexec "$@"\n' >"$T/bin/timeout"   # [--opt=v]... <duration> <cmd>
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_BOXES/gh.log"
case "$1 $2" in
  "issue view") echo "${STUB_LABEL:-db:building}" ;;
  "issue edit") ;;
  api\ *)
    # api [-X METHOD] <path> [--paginate] [--jq <filter>]: the answer is
    # $STUB_BOXES/api/<path with / as _>.json, or [] when there is none.
    shift; [ "$1" = -X ] && shift 2
    f="$STUB_BOXES/api/${1//\//_}.json"; q=.
    while [ $# -gt 0 ]; do [ "$1" = --jq ] && q=$2; shift; done
    if [ -f "$f" ]; then jq -r "$q" "$f"; else echo '[]' | jq -r "$q"; fi ;;
  *) echo "stub gh: unsupported: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$T/bin/"*

export PATH="$T/bin:$PATH" STUB_BOXES="$T/boxes" STUB_ORIGIN="$T/origin.git" STUB_RS="$RS" \
  FACTORY_STATE="$T/state" FACTORY_ENV=/dev/null FACTORY_SLEEP=true FACTORY_NOW=1764590400 \
  FACTORY_INSTALL_JJ=0 FEATURE_VCS=git FEATURE_VERIFY_EACH_COMMIT=1 TYPESAFE_API_KEY=test-key \
  FEATURE_ADR_REVIEW=never

PASS=0 FAILED=0
check() { # check <name> <actual> <expected>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok   $1"
  else FAILED=$((FAILED + 1)); echo "FAIL $1: got '$2', want '$3'"; fi
}
st() { jq -r --arg k "$2" '.[$k] // ""' "$T/state/runs/$1/state.json"; }
tag_of() { grep "^$2=" "$T/boxes/$1/tags" | tail -n 1 | cut -d= -f2-; }
drive() { OUT=$(bash "$FACTORY" drive "$1" 2>&1); RC=$?; [ "${VERBOSE:-0}" = 1 ] && printf '     %s\n' "$OUT"; return 0; }
URL=https://github.com/acme/widget/issues/1
# reviews <dir> <lane>...: how many of the lanes wrote a review there.
reviews() { local d=$1 n=0 l; shift; for l in "$@"; do [ -f "$d/$l.md" ] && n=$((n + 1)); done; echo "$n"; }

# --- a full run ----------------------------------------------------------------------
ID=$(bash "$FACTORY" start "$URL" --pr-mode ready 2>/dev/null)
check "start: a run is recorded" "$(st "$ID" status):$(st "$ID" phase)" "new:intake"
touch "$T/boxes/.placeholder"
drive "$ID"
B=$(st "$ID" box)
check "run: exits 0" "$RC" 0
check "run: one box created" "$B" sbx_1
check "run: passes" "$(st "$ID" outcome)" pass
check "run: finished" "$(st "$ID" status)" finished
check "run: the driver's lock is released" "$([ -e "$T/state/runs/$ID/drive.lock" ] && echo held || echo free):$(grep -c unbound <<<"$OUT")" free:0
check "run: the worker did every phase, in order" "$(tr '\n' ' ' <"$T/boxes/$B/phases")" \
  "intake:1 workspace:1 plan:1 plan:1 design-revise:1 design-revise:2 implement:1 implement:2 code-fix:1 publish:1 report:1 "
check "run: the box is named for the issue" "$(cat "$T/boxes/$B/name")" "feature widget#1"
check "run: the box was created for the issue" "$(tag_of "$B" feature.issue):$(grep -c '^FEATURE_ISSUE_URL='"$URL"'$' "$T/boxes/$B/env")" "1:1"
check "run: the worker gets GitHub for its repository and TypeSafe for its API only" \
  "$(grep -c 'policy=.*github-worker.json,owner=acme,repo=widget' "$T/boxes/$B/binds"):$(grep -c 'TYPESAFE_API_KEY@api.typesafe.ai' "$T/boxes/$B/binds")" "1:1"
check "run: with no fork, the worker pushes to the repository itself" \
  "$(grep -c 'owner=acme,repo=widget,push_owner=acme,push_repo=widget$' "$T/boxes/$B/binds"):$(grep -c '^FEATURE_PUSH_REPO=acme/widget$' "$T/boxes/$B/env")" "1:1"
check "forks: a listed repository pushes to its fork" \
  "$(FEATURE_FORKS='other/x=me/x, acme/widget=me/widget' bash -c '. "$0/lib/common.sh"; push_repo acme/widget' "$HERE/..")" "me/widget"
check "forks: an unlisted repository pushes to itself" \
  "$(FEATURE_FORKS='other/x=me/x' bash -c '. "$0/lib/common.sh"; push_repo acme/widget' "$HERE/..")" "acme/widget"
check "forks: the lead asks to delegate the fork with its repository" \
  "$(FEATURE_AUTO_REPOS=acme/widget,acme/other FEATURE_FORKS=acme/widget=me/widget "$HERE/../bin/request-access" --print | grep -o 'push_owner=[a-z]* --policy-arg push_repo=[a-z]*' | tr '\n' ' ')" \
  "push_owner=me --policy-arg push_repo=widget push_owner=acme --policy-arg push_repo=other "
check "limit: noticed in the transcript" "$(grep -c 'usage limit (You.ve hit your limit' "$T/state/runs/$ID/drive.log")" 1
check "limit: told to carry on once it reset" "$(grep -c '^Your usage limit has reset' "$T/boxes/$B/inbox")" 1
check "design review: round 1's major finding forced round 2" "$(st "$ID" attempt.design-review)" 2
check "design review: three lanes per round" "$(reviews "$T/boxes/$B/home/feature-run/design-review/attempt-1" architecture testing security)" 3
check "implement: the failed check spent an attempt" "$(st "$ID" attempt.implement)" 2
check "implement: its complaint became the feedback file" \
  "$(grep -c 'no commits ahead' "$T/boxes/$B/home/feature-run/feedback/implement-1.txt")" 1
check "implement: attempt 2 was told to read it, and did" \
  "$(grep -c 'feedback/implement-1.txt first' "$T/boxes/$B/inbox"):$([ -f "$T/boxes/$B/read-feedback" ] && echo read)" "1:read"
check "code review: four lanes, one round" "$(reviews "$T/boxes/$B/home/feature-run/code-review/attempt-1" correctness design tests security)" 4
check "checks: run.json records the judged verdicts" \
  "$(jq -r '[.["feature.design_review.verdict"], .["feature.code_review.verdict"], .["feature.verify.status"]] | join(" ")' "$T/boxes/$B/home/feature-run/run.json")" \
  "approved approved pass"
check "report: the PR is recorded" "$(st "$ID" pr_url)" https://github.com/acme/widget/pull/9
check "report: the review watch starts from the finished PR" "$(cat "$T/state/poll/review-acme__widget-9")" "0 0"
check "report: building swapped for done" "$(grep -c 'issue edit .* --remove-label db:building --add-label db:done' "$T/boxes/gh.log")" 1
check "report: a passed box with a PR is stopped and kept" "$(cat "$T/boxes/$B/status"):$(tag_of "$B" feature.status)" "stopped:passed"
drive "$ID"
check "rerun: a finished run is left alone" "$RC:$(grep -c 'already finished' <<<"$OUT")" "0:1"
IDR=$(bash "$FACTORY" start "$URL" --pr-mode ready 2>/dev/null)
drive "$IDR"
check "rerun: the kept box of a passed run is reused" "$(st "$IDR" box):$(grep -c 'reusing box' "$T/state/runs/$IDR/drive.log")" "$B:1"

# --- intake stops the run ----------------------------------------------------------
: >"$T/boxes/gh.log"
URL2=https://github.com/acme/widget/issues/2
ID2=$(STUB_SCENARIO=needs_info bash "$FACTORY" start "$URL2" 2>/dev/null)
STUB_SCENARIO=needs_info drive "$ID2"
B2=$(st "$ID2" box)
check "gate: needs_info fails the run at the gate" "$(st "$ID2" outcome):$(st "$ID2" failed_phase)" "fail:gate"
check "gate: the intake's stop reason is kept" "$(st "$ID2" stop_reason)" "intake:needs_info: which format?"
check "gate: nothing after the gate ran" "$(tr '\n' ' ' <"$T/boxes/$B2/phases")" "intake:1 report:1 "
check "gate: the report is told why" "$(grep -c 'It failed in phase gate: intake:needs_info' "$T/boxes/$B2/inbox")" 1
check "gate: building swapped for needs-info" "$(grep -c -- '--add-label db:needs-info' "$T/boxes/gh.log")" 1
check "gate: a failed box is stopped and kept" "$(cat "$T/boxes/$B2/status"):$(tag_of "$B2" feature.status)" "stopped:fail"

# --- a rerun reuses the kept box ---------------------------------------------------
# An earlier lead kept it: this lead adopts it first.
touch "$T/boxes/$B2/orphan"
ID3=$(STUB_ADOPT=deny bash "$FACTORY" start "$URL2" 2>/dev/null)
STUB_ADOPT=deny drive "$ID3"
check "adopt: a refused adoption fails the run at start" "$(st "$ID3" failed_phase):$(cat "$T/boxes/$B2/status")" "start:stopped"
ID3=$(bash "$FACTORY" start "$URL2" 2>/dev/null)
echo intake >"$T/boxes/$B2/block-on"   # the worker asks a person once
# An earlier run's reviews and feedback, left in the kept box.
OLD="$T/boxes/$B2/home/feature-run"; mkdir -p "$OLD/code-review/attempt-1" "$OLD/feedback"
echo "[major] stale" >"$OLD/code-review/attempt-1/design.md"; echo stale >"$OLD/feedback/implement-1.txt"
drive "$ID3"
check "reuse: the earlier run's reviews are moved aside" \
  "$(cat "$OLD/previous/before-$ID3/code-review/attempt-1/design.md"):$(cat "$OLD/previous/before-$ID3/feedback/implement-1.txt")" "[major] stale:stale"
check "reuse: the code review is written anew, not taken from the earlier run" \
  "$(reviews "$OLD/code-review/attempt-1" correctness design tests security):$(grep -c stale "$OLD/code-review/attempt-1/design.md")" "4:0"
check "reuse: the kept box is started again" "$(st "$ID3" box):$(grep -c 'reusing box' "$T/state/runs/$ID3/drive.log")" "$B2:1"
check "adopt: an earlier lead's box is adopted (after the refused request)" "$(grep -c "^adopt $B2 " "$T/boxes/calls.log"):$(test -f "$T/boxes/$B2/orphan" && echo orphan || echo led)" "2:led"
check "adopt: the adopted box gets both secrets again" \
  "$(grep -c '^factory-github --as GH_TOKEN --policy .*github-worker.json --policy-arg owner=acme --policy-arg repo=widget --policy-arg push_owner=acme --policy-arg push_repo=widget$' "$T/boxes/$B2/rebinds"):$(grep -c '^factory-typesafe --as TYPESAFE_API_KEY --route api.typesafe.ai$' "$T/boxes/$B2/rebinds")" "1:1"
check "reuse: the lead's worker skills are copied in" "$(test -f "$T/boxes/$B2/home/.claude/skills/feature-from-issue/SKILL.md" && echo yes)" yes
check "reuse: no new box" "$(set -- "$T/boxes"/sbx_*; echo $#)" 2
check "reuse: the rerun passes" "$(st "$ID3" outcome)" pass
# A box this lead kept itself gets its secrets renewed too.
URL4=https://github.com/acme/widget/issues/4
ID4=$(bash "$FACTORY" start "$URL4" 2>/dev/null); STUB_SCENARIO=needs_info drive "$ID4"; B4=$(st "$ID4" box)
ID4=$(bash "$FACTORY" start "$URL4" 2>/dev/null); drive "$ID4"
check "reuse: a led box is reused, not adopted" "$(st "$ID4" box):$(grep -c "^adopt $B4 " "$T/boxes/calls.log")" "$B4:0"
check "reuse: a led box gets both secrets renewed" \
  "$(grep -c '^factory-github --as GH_TOKEN ' "$T/boxes/$B4/rebinds"):$(grep -c '^factory-typesafe --as TYPESAFE_API_KEY ' "$T/boxes/$B4/rebinds")" "1:1"
check "blocked: logged for the person, then waited out" "$(grep -c 'waiting on a person (blocked:question)' "$T/state/runs/$ID3/drive.log")" 1

# --- a manual run's labels are left alone -----------------------------------------
: >"$T/boxes/gh.log"
check "labels: a run without the building label" "$(STUB_LABEL=enhancement bash -c '
  ID=$(bash "'"$FACTORY"'" start https://github.com/acme/widget/issues/3 2>/dev/null)
  bash "'"$FACTORY"'" drive "$ID" >/dev/null 2>&1; grep -c "issue edit" "'"$T"'/boxes/gh.log"')" 0

: >"$T/boxes/gh.log"
check "labels: Gas City's gc:building is not this factory's to change" "$(STUB_LABEL=gc:building bash -c '
  ID=$(bash "'"$FACTORY"'" start https://github.com/acme/widget/issues/4 2>/dev/null)
  bash "'"$FACTORY"'" drive "$ID" >/dev/null 2>&1; grep -c "issue edit" "'"$T"'/boxes/gh.log"')" 0

# --- a person must decide: the worker records it ------------------------------
: >"$T/boxes/gh.log"
ID5=$(STUB_NEEDS_HUMAN=workspace bash "$FACTORY" start https://github.com/acme/widget/issues/5 2>/dev/null)
STUB_NEEDS_HUMAN=workspace drive "$ID5"; B5=$(st "$ID5" box)
check "needs-human: the run stops at the phase" "$(st "$ID5" outcome):$(st "$ID5" failed_phase)" "fail:workspace"
check "needs-human: the question is kept" "$(st "$ID5" needs_human)" "Should exports be CSV or JSON?"
check "needs-human: the report is told to put it on the issue" "$(grep -c 'a person must decide something.*CSV or JSON' "$T/boxes/$B5/inbox")" 1
check "needs-human: labelled needs-info" "$(grep -c -- '--add-label db:needs-info' "$T/boxes/gh.log")" 1
check "needs-human: the box is stopped, tagged for a person" "$(cat "$T/boxes/$B5/status"):$(tag_of "$B5" feature.status)" "stopped:needs-human"

# --- a question in the box that waits for its answer ---------------------------
: >"$T/boxes/gh.log"
ID6=$(bash "$FACTORY" start https://github.com/acme/widget/issues/6 2>/dev/null)
echo plan >"$T/boxes/next-stuck-on"   # the next box made asks at plan
drive "$ID6"; B6=$(st "$ID6" box)
check "question: waited for with no time limit, and the run passes" "$(st "$ID6" outcome):$(st "$ID6" needs_human)" "pass:"
check "question: never dismissed" "$(grep -c "^send-key $B6 Escape" "$T/boxes/calls.log")" 0
check "question: no needs-info" "$(grep -c -- '--add-label db:needs-info' "$T/boxes/gh.log")" 0
check "worker env: Claude Code's 2-minute auto-block is off" "$(grep -c '^CLAUDE_CODE_DISABLE_DANGEROUS_RM_TIMEOUT=1$' "$T/boxes/$B6/env")" 1

# --- a run that prints no JSON: the box is found by its tag ---------------------
ID7=$(bash "$FACTORY" start https://github.com/acme/widget/issues/7 2>/dev/null)
STUB_RUN_TABLE=1 drive "$ID7"
check "no json: the box is found by its run tag, and the run passes" "$(st "$ID7" box | grep -c '^sbx_'):$(st "$ID7" outcome)" "1:pass"

# --- a bugfix run ----------------------------------------------------------------------
: >"$T/boxes/gh.log"
BURL=https://github.com/acme/widget/issues/8
BID=$(bash "$FACTORY" start "$BURL" --workflow bugfix 2>/dev/null)
drive "$BID"; BB=$(st "$BID" box)
check "bugfix: passes" "$(st "$BID" outcome)" pass
check "bugfix: the worker did every bugfix phase, in order" "$(tr '\n' ' ' <"$T/boxes/$BB/phases")" \
  "intake:1 workspace:1 reproduce:1 reproduce:2 plan:1 plan:1 design-revise:1 design-revise:2 fix:1 fix:2 code-fix:1 publish:1 report:1 "
check "bugfix: every phase used the bugfix skill" \
  "$(grep -c 'Use the bugfix-from-issue skill' "$T/boxes/$BB/inbox"):$(grep -c 'feature-from-issue' "$T/boxes/$BB/inbox")" "12:0"
check "bugfix: the box is named and tagged for the workflow" \
  "$(cat "$T/boxes/$BB/name"):$(tag_of "$BB" feature.workflow):$(grep -c '^FEATURE_WORKFLOW=bugfix$' "$T/boxes/$BB/env")" "bugfix widget#8:bugfix:1"
check "bugfix: a reproduction that does not show the bug spent an attempt" \
  "$(grep -c 'exits 0 on the unfixed base' "$T/boxes/$BB/home/feature-run/feedback/reproduce-1.txt"):$([ -f "$T/boxes/$BB/read-repro-feedback" ] && echo read)" "1:read"
check "bugfix: the lead keeps the confirmed reproduction's hash" \
  "$(st "$BID" repro_sha256)" "$(jq -r '.["feature.repro.sha256"]' "$T/boxes/$BB/home/feature-run/run.json")"
check "bugfix: the fix check saw the bug gone" "$(jq -r '.["feature.repro.last_exit"]' "$T/boxes/$BB/home/feature-run/run.json")" 0
check "bugfix: the bugfix reviewers ran" \
  "$(reviews "$T/boxes/$BB/home/feature-run/design-review/attempt-1" rootcause testing security):$(reviews "$T/boxes/$BB/home/feature-run/code-review/attempt-1" correctness scope tests security)" "3:4"
check "bugfix: building swapped for done" "$(grep -c -- '--add-label db:done' "$T/boxes/gh.log")" 1

# --- a bugfix run whose fix edits the frozen reproduction ------------------------
BID2=$(bash "$FACTORY" start https://github.com/acme/widget/issues/9 --workflow bugfix 2>/dev/null)
STUB_TAMPER=1 drive "$BID2"; BB2=$(st "$BID2" box)
check "tamper: an edited reproduction is refused" \
  "$(grep -c 'changed after the reproduce phase confirmed it' "$T/boxes/$BB2/home/feature-run/feedback/fix-1.txt")" 1
check "tamper: restored, the run passes" "$(st "$BID2" outcome)" pass

# --- a bugfix run never reuses a feature run's box --------------------------------
BID3=$(bash "$FACTORY" start https://github.com/acme/widget/issues/5 --workflow bugfix 2>/dev/null)
drive "$BID3"
check "bugfix: a kept feature box for the same issue is not reused" "$(st "$BID3" box | grep -vxc "$B5")" 1

# --- a conflict run -----------------------------------------------------------------
: >"$T/boxes/gh.log"
start_conflict() { bash -c '. "$1/lib/common.sh"; . "$1/lib/poll.sh"; start_run "$2" ready conflict "" "$3"' _ "$HERE/.." "$@" 2>/dev/null; }
check "conflict: a run needs its pull request" "$(start_conflict https://github.com/acme/widget/issues/20 "" || echo refused)" refused
CID=$(start_conflict https://github.com/acme/widget/issues/20 https://github.com/acme/widget/pull/21)
drive "$CID"; CB=$(st "$CID" box)
check "conflict: only the resolve phase runs, with no report" "$(tr '\n' ' ' <"$T/boxes/$CB/phases")" "resolve:1 "
check "conflict: the worker is given the pull request" "$(cat "$T/boxes/$CB/pr-seen")" https://github.com/acme/widget/pull/21
check "conflict: the run passes and its box is kept" "$(st "$CID" outcome):$(cat "$T/boxes/$CB/status")" pass:stopped
check "conflict: building swapped back for done" "$(grep -c 'issue edit .*issues/20 --remove-label db:building --add-label db:done' "$T/boxes/gh.log")" 1

# --- a feature run with ADR review -------------------------------------------------
: >"$T/boxes/gh.log"; mkdir -p "$T/boxes/api"
export STUB_VERIFY=true   # the ADR commits come before the code
AID=$(FEATURE_ADR_REVIEW=always bash "$FACTORY" start https://github.com/acme/widget/issues/10 2>/dev/null)
drive "$AID"; AB=$(st "$AID" box); ARUN="$T/boxes/$AB/home/feature-run"
check "adr: the run parks for a person" "$(st "$AID" status):$(st "$AID" phase):$(st "$AID" adr_step)" "parked:adr-review:parked"
check "adr: plan, design review, then publish" "$(tr '\n' ' ' <"$T/boxes/$AB/phases")" \
  "intake:1 workspace:1 plan:1 plan:1 design-revise:1 design-revise:2 adr-publish:1 "
check "adr: the box gets the setting" "$(grep -c '^FEATURE_ADR_REVIEW=always$' "$T/boxes/$AB/env")" 1
check "adr: the ADR is on the pushed branch" "$(git --git-dir="$T/origin.git" show feature/1-x:docs/adr/0001-x.md | head -n 1)" "# 1. X"
check "adr: the run gives up its slot" "$(grep -c -- '--remove-label db:building --add-label db:adr-review' "$T/boxes/gh.log")" 1
check "adr: the box is stopped while it waits" "$(cat "$T/boxes/$AB/status"):$(tag_of "$AB" feature.status)" "stopped:adr-review"
check "adr: an old approval label is cleared" "$(grep -c 'api -X DELETE repos/acme/widget/issues/9/labels/db:adr-approved' "$T/boxes/gh.log")" 1
SHA1=$(st "$AID" adr_sha256)
drive "$AID"
check "adr: driving a parked run does nothing" "$(grep -c 'parked for ADR review; the poll resumes it' <<<"$OUT"):$(wc -l <"$T/boxes/$AB/phases" | tr -d ' ')" "1:7"

# The person reviews; the poll resumes the run to revise.
printf '{"id":501,"user":{"login":"thedadams"},"state":"COMMENTED","body":"Use JSON."}' >"$T/boxes/api/repos_acme_widget_pulls_9_reviews_501.json"
printf '[{"id":7001,"path":"docs/adr/0001-x.md","line":3,"body":"Why not streaming?","diff_hunk":"@@ -1 +1 @@"}]' >"$T/boxes/api/repos_acme_widget_pulls_9_reviews_501_comments.json"
printf '{"id":601,"user":{"login":"thedadams"},"body":"Add a flag too."}' >"$T/boxes/api/repos_acme_widget_issues_comments_601.json"
rset_t() { local f="$T/state/runs/$1/state.json"; shift; jq -n --slurpfile s "$f" '$s[0] + $ARGS.named' "$@" >"$f.tmp" && mv "$f.tmp" "$f"; }
rset_t "$AID" --arg status running --arg adr_resume revise --arg adr_new_reviews 501 --arg adr_new_comments 601
drive "$AID"
check "adr: resuming renews the box's secrets" "$(grep -c -e '^factory-github ' -e '^factory-typesafe ' "$T/boxes/$AB/rebinds")" 2
check "adr: revise, review again, republish, park again" "$(tr '\n' ' ' <"$T/boxes/$AB/phases")" \
  "intake:1 workspace:1 plan:1 plan:1 design-revise:1 design-revise:2 adr-publish:1 adr-revise:1 design-revise:3 adr-publish:1 "
check "adr: the person's words reach the worker" "$(grep -c -e 'Use JSON.' -e 'Why not streaming?' -e 'Add a flag too.' "$ARUN/adr-review/round-1/feedback.md")" 3
check "adr: every item to answer is listed" "$(tr '\n' ',' <"$ARUN/adr-review/round-1/ids.txt")" "review 501,review-comment 7001,comment 601,"
check "adr: the revision went through the design reviewers again" "$(reviews "$ARUN/design-review/attempt-3" architecture testing security)" 3
check "adr: the revised ADR is pushed" "$(git --git-dir="$T/origin.git" show feature/1-x:docs/adr/0001-x.md | tail -n 1)" "- revised in round 1"
check "adr: parked again, with the new ADR's hash" "$(st "$AID" status):$([ "$(st "$AID" adr_sha256)" != "$SHA1" ] && echo new)" "parked:new"

# The person approves.
rset_t "$AID" --arg status running --arg adr_resume approved
drive "$AID"
check "adr: approved, the run implements and finishes" "$(st "$AID" outcome):$(tail -n 4 "$T/boxes/$AB/phases" | tr '\n' ' ')" \
  "pass:implement:1 code-fix:1 publish:1 report:1 "
check "adr: the checks after approval (implement, code review, publish) get the approved ADR's hash" \
  "$(grep -c "FEATURE_ADR_SHA256=$(st "$AID" adr_sha256)" "$T/boxes/calls.log")" 3

# A relabel after a stop starts a new run. An earlier run that had this
# same ADR approved in this same PR spares it the review; feedback since
# that approval does not.
PRIOR=acme__widget__10-20000101T000000Z; mkdir -p "$T/state/runs/$PRIOR"
jq -n --arg id "$PRIOR" --arg sha "$SHA1" '{id: $id, repo: "acme/widget", issue: "10", status: "finished", outcome: "fail",
  adr_step: "approved", adr_sha256: $sha, pr_url: "https://github.com/acme/widget/pull/9", adr_seen_review: "700", adr_seen_comment: "800"}' \
  >"$T/state/runs/$PRIOR/state.json"
printf '[{"id":700,"user":{"login":"thedadams"},"state":"COMMENTED"},{"id":701,"user":{"login":"mallory"},"state":"COMMENTED"},{"id":702,"user":{"login":"thedadams"},"state":"APPROVED"}]' \
  >"$T/boxes/api/repos_acme_widget_pulls_9_reviews.json"
: >"$T/boxes/gh.log"
newbranch() { git --git-dir="$T/origin.git" branch -q -D feature/1-x; }   # each run here has a new box and branch
newbranch; RID=$(FEATURE_ADR_REVIEW=always bash "$FACTORY" start https://github.com/acme/widget/issues/10 2>/dev/null)
FEATURE_AUTO_ALLOW=thedadams drive "$RID"
check "adr: an earlier approval of the same ADR is not asked for again" \
  "$(st "$RID" outcome):$(st "$RID" adr_step):$(grep -c "had it approved" "$T/state/runs/$RID/drive.log")" "pass:approved:1"
check "adr: and its approval label is left alone" "$(grep -c 'DELETE .*db:adr-approved' "$T/boxes/gh.log")" 0
printf '{"id":801,"user":{"login":"thedadams"}}' | jq -s . >"$T/boxes/api/repos_acme_widget_issues_9_comments.json"
newbranch; RID2=$(FEATURE_ADR_REVIEW=always bash "$FACTORY" start https://github.com/acme/widget/issues/10 2>/dev/null)
FEATURE_AUTO_ALLOW=thedadams drive "$RID2"
check "adr: feedback since that approval asks again" "$(st "$RID2" status):$(st "$RID2" adr_step)" parked:parked
rm -f "$T/boxes/api/repos_acme_widget_issues_9_comments.json"
sed -i.bak 's/"adr_sha256": "[^"]*"/"adr_sha256": "other"/' "$T/state/runs/$PRIOR/state.json"
rset_t "$RID2" --arg status finished
newbranch; RID3=$(FEATURE_ADR_REVIEW=always bash "$FACTORY" start https://github.com/acme/widget/issues/10 2>/dev/null)
FEATURE_AUTO_ALLOW=thedadams drive "$RID3"
check "adr: a changed ADR asks again" "$(st "$RID3" status)" parked
rset_t "$RID3" --arg status finished
unset STUB_VERIFY

# --- a review run: a person's review of the PR, addressed in the kept box -------------
: >"$T/boxes/gh.log"
start_review() { bash -c '. "$1/lib/common.sh"; . "$1/lib/poll.sh"; start_run "$2" ready review "" "$3"' _ "$HERE/.." "$@" 2>/dev/null; }
check "review: a run needs its pull request" "$(start_review "$URL" "" || echo refused)" refused
VID=$(start_review "$URL" https://github.com/acme/widget/pull/9)
rset_t "$VID" --arg of feature --arg review_new_reviews 501 --arg review_new_comments 601
KEPT=$(st "$IDR" box)
drive "$VID"; VRUN="$T/boxes/$KEPT/home/feature-run"
check "review: it works in the issue's kept box" "$(st "$VID" box):$(grep -c 'reusing box' "$T/state/runs/$VID/drive.log")" "$KEPT:1"
check "review: address, a code review round, then respond, with no report" \
  "$(tail -n 3 "$T/boxes/$KEPT/phases" | tr '\n' ' ')" "address:1 code-fix:1 respond:1 "
check "review: the person's words reach the worker" "$(grep -c -e 'Use JSON.' -e 'Why not streaming?' -e 'Add a flag too.' "$T/boxes/$KEPT/review-seen")" 3
check "review: every item to answer is listed" "$(tr '\n' ',' <"$VRUN/pr-review/$VID/ids.txt")" "review 501,review-comment 7001,comment 601,"
check "review: the code reviewers reviewed the change" "$(reviews "$VRUN/code-review/attempt-1" correctness design tests security)" 4
check "review: the fix is pushed" "$(git --git-dir="$T/origin.git" log -1 --format=%s feature/1-x)" "fix: address review"
check "review: passes, back to done, box kept" \
  "$(st "$VID" outcome):$(grep -c -- '--remove-label db:building --add-label db:done' "$T/boxes/gh.log"):$(cat "$T/boxes/$KEPT/status")" "pass:1:stopped"

# --- status --------------------------------------------------------------------------
check "status: lists every run" "$(bash "$FACTORY" status | tail -n +2 | wc -l | tr -d ' ')" 22
check "status: shows each run's workflow" "$(bash "$FACTORY" status | grep -c ' bugfix ')" 3

echo
echo "$PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
