#!/usr/bin/env bash
# Offline tests for the label poller (lib/poll.sh, run as `factory poll`).
#
# Ported from Gas City (my-city/assets/feature-from-issue/tests/
# poll-labels.test.sh). A stub `gh` keeps each repository's issues (labels
# and label events) in a JSON file, and a stub `discobox` stands in for the
# lead's API access. A started run is a run directory in the lead's state.
# Run: bash tests/poll.test.sh

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FACTORY="$HERE/../bin/factory"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/gh" "$T/state"

# --- stub gh -------------------------------------------------------------------
# Data: $T/gh/<owner__repo>.json = {"labels":[...], "issues":[{number,url,state,labels,events}]}
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
db() { printf '%s/%s.json' "$STUB_GH" "${1//\//__}"; }
opt() { # opt <name> <args...>: value after --name
  local n=$1; shift
  while [ $# -gt 0 ]; do [ "$1" = "--$n" ] && { printf '%s' "$2"; return; }; shift; done
}
jqarg() { local q; q=$(opt jq "$@"); [ -n "$q" ] && printf '%s' "$q" || printf '.'; }
echo "$*" >>"$STUB_GH/calls.log"
case "$1 $2" in
  "issue list")
    repo=$(opt repo "$@"); label=$(opt label "$@")
    [ "${STUB_GH_LIST_FAIL:-0}" = 1 ] && exit 1
    # gh lists labels as objects with a name.
    jq -c --arg l "$label" '[.issues[] | select(.state == "open" and (.labels | index($l))) | .labels |= map({name: .})]' "$(db "$repo")" \
      | jq -r "$(jqarg "$@")" ;;
  "issue edit")
    num=$3; repo=$(opt repo "$@"); rm_l=$(opt remove-label "$@"); add_l=$(opt add-label "$@")
    f=$(db "$repo")
    jq --argjson n "$num" --arg r "$rm_l" --arg a "$add_l" \
      '.issues |= map(if .number == $n then .labels = ((.labels - [$r]) + [$a] | unique) else . end)' \
      "$f" >"$f.tmp" && mv "$f.tmp" "$f" ;;
  "label list") jq -r '.labels[]' "$(db "$(opt repo "$@")")" ;;
  "label create")
    f=$(db "$(opt repo "$@")")
    jq --arg l "$3" '.labels += [$l]' "$f" >"$f.tmp" && mv "$f.tmp" "$f" ;;
  "api repos/"*/branches/*)
    # repos/<owner>/<repo>/branches/<b>: the base's tip, .base_sha in the data.
    IFS=/ read -r _ o r _ _ <<<"$2"
    jq -c '{commit: {sha: (.base_sha // "base1")}}' "$(db "$o/$r")" | jq -r "$(jqarg "$@")" ;;
  "api repos/"*)
    # repos/<owner>/<repo>/(issues|pulls)/<n>[/<what>]. A pull request is
    # an issue here too, with reviews, inline review comments and comments;
    # .mergeable is null unless a test sets it.
    IFS=/ read -r _ o r kind num what <<<"$2"
    case $kind/$what in
      */events) f='.events // []' ;;
      */labels) f='.labels | map({name: .})' ;;
      */reviews) f='.reviews // []' ;;
      pulls/comments) f='.review_comments // []' ;;
      */comments) f='.comments // []' ;;
      */) f='{state: (.state // "open"), mergeable: .mergeable, base: {ref: "main"}}' ;;
      *) echo "stub gh: unsupported: $*" >&2; exit 2 ;;
    esac
    jq -c --argjson n "$num" ".issues[] | select(.number == \$n) | $f" "$(db "$o/$r")" \
      | jq -r "$(jqarg "$@")" ;;
  *) echo "stub gh: unsupported: $*" >&2; exit 2 ;;
esac
EOF

# --- stub discobox ---------------------------------------------------------------
# STUB_DISCOBOX_DOWN=1: the lead has no API access (the preflight fails).
# Worker boxes: $T/boxes/<id>/{repo,issue}; an "orphan" file means an
# earlier lead kept it; "archived" means `rm` archived it.
# STUB_ADOPT=deny: a person refuses the adoption.
cat >"$T/bin/discobox" <<'EOF'
#!/usr/bin/env bash
[ "${STUB_DISCOBOX_DOWN:-0}" = 1 ] && { echo "discobox: API access is off for this discobox" >&2; exit 1; }
B=$STUB_BOXES; echo "$*" >>"$B/calls.log"
live() { local d; for d in "$B"/sbx_*; do [ -d "$d" ] && printf '%s\n' "${d##*/}"; done; }   # archived too, as discobox lists them
case "$1" in
  ls)
    case "$*" in
      *"--parent me"*) for b in $(live); do [ -e "$B/$b/orphan" ] || echo "$b"; done ;;
      *"-o json"*) for b in $(live); do jq -n --arg id "$b" --arg r "$(cat "$B/$b/repo")" --arg n "$(cat "$B/$b/issue")" \
                     --arg s "$([ -e "$B/$b/archived" ] && echo archived || echo stopped)" \
                     '{id: $id, runtime: {state: $s}, meta: {tags: {"feature.run": "", "feature.repo": $r, "feature.issue": $n}}}'; done | jq -s '{sandboxes: (if length == 0 then null else . end)}' ;;   # discobox prints null for none
    esac ;;
  adopt) [ "${STUB_ADOPT:-approve}" = approve ] || exit 1; rm -f "$B/$2/orphan" ;;
  rm) [ -e "$B/$2/orphan" ] && { echo "403 direct parent permission required" >&2; exit 1; }; touch "$B/$2/archived" ;;
  *) echo "stub discobox: unsupported: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$T/bin/gh" "$T/bin/discobox"

export PATH="$T/bin:$PATH" STUB_GH="$T/gh" STUB_BOXES="$T/boxes" FACTORY_STATE="$T/state" FACTORY_ENV=/dev/null \
  FEATURE_AUTO_REPOS=libarrie/libarrie FEATURE_AUTO_ALLOW=thedadams FEATURE_AUTO_MAX_ACTIVE=3 \
  FEATURE_AUTO_PR_MODE=draft

# issue <n> <labeller> <labels...>: an open issue whose last db:build label
# event was by <labeller>.
reset() { for r in libarrie__libarrie acme__other; do echo '{"labels":[],"issues":[]}' >"$T/gh/$r.json"; done; rm -rf "$T/state" "$T/boxes"; mkdir -p "$T/state" "$T/boxes"; : >"$T/gh/calls.log"; }
# wbox <id> <issue> [orphan]: a worker box for libarrie/libarrie#<issue>.
wbox() { mkdir -p "$T/boxes/$1"; echo libarrie/libarrie >"$T/boxes/$1/repo"; echo "$2" >"$T/boxes/$1/issue"; [ -z "${3:-}" ] || touch "$T/boxes/$1/orphan"; }
archived() { [ -e "$T/boxes/$1/archived" ] && echo yes || echo no; }
# settle <file>: wait (up to 5s) for a background adoption to finish.
settle() { for _ in $(seq 50); do { [ ! -e "$1" ] || [ "$(cat "$1")" = denied ]; } && return; sleep 0.1; done; }
issue() {
  local repo=${REPO:-libarrie/libarrie} n=$1 who=$2 f; shift 2
  f="$T/gh/${repo//\//__}.json"
  jq --argjson n "$n" --arg u "https://github.com/$repo/issues/$n" --arg w "$who" \
     --argjson l "$(printf '%s\n' "$@" | jq -R . | jq -s .)" \
     '.issues += [{number: $n, url: $u, state: "open", labels: $l,
        events: [{event: "labeled", label: {name: "db:build"}, actor: {login: "someone-earlier"}},
                 {event: "labeled", label: {name: "db:build"}, actor: {login: $w}}]}]' \
     "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}
# pr <n> <labels...>: an open pull request (PRs are issues to GitHub).
pr() {
  local f="$T/gh/libarrie__libarrie.json" n=$1; shift
  jq --argjson n "$n" --argjson l "$(printf '%s\n' "$@" | grep . | jq -R . | jq -s .)" \
    '.issues += [{number: $n, url: "https://github.com/libarrie/libarrie/pull/\($n)", state: "open",
                  labels: $l, events: [], reviews: [], comments: []}]' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}
# on <n> <jq>: change issue or PR <n>.
on() { local f="$T/gh/libarrie__libarrie.json"; jq --argjson n "$1" "(.issues[] | select(.number == \$n)) |= ($2)" "$f" >"$f.tmp" && mv "$f.tmp" "$f"; }
# parked <id> <issue> <pr>: a run parked for ADR review; the newest review
# and comment on its PR when it parked were 10 and 20.
parked() {
  mkdir -p "$T/state/runs/$1"
  jq -n --arg id "$1" --arg n "$2" --arg pr "https://github.com/libarrie/libarrie/pull/$3" \
    '{id: $id, repo: "libarrie/libarrie", issue: $n, url: "https://github.com/libarrie/libarrie/issues/\($n)",
      workflow: "feature", adr_review: "always", status: "parked", phase: "adr-review", adr_step: "parked",
      pr_url: $pr, adr_seen_review: "10", adr_seen_comment: "20"}' >"$T/state/runs/$1/state.json"
}
# finished <id> <issue> <pr>: a run that passed and opened PR <pr>.
finished() {
  mkdir -p "$T/state/runs/$1"
  jq -n --arg id "$1" --arg n "$2" --arg pr "https://github.com/libarrie/libarrie/pull/$3" \
    '{id: $id, repo: "libarrie/libarrie", issue: $n, url: "https://github.com/libarrie/libarrie/issues/\($n)",
      workflow: "feature", status: "finished", outcome: "pass", pr_url: $pr}' >"$T/state/runs/$1/state.json"
}
st() { jq -r --arg k "$2" '.[$k] // ""' "$T/state/runs/$1/state.json"; }
labels_of() { local repo=${REPO:-libarrie/libarrie}; jq -r --argjson n "$1" '.issues[] | select(.number == $n) | .labels | join(",")' "$T/gh/${repo//\//__}.json"; }
runs() { local n=0 d; for d in "$T/state/runs"/*/; do [ -d "$d" ] && n=$((n + 1)); done; echo "$n"; }
run_of() { # run_of <repo> <n>: the run's state.json for the issue
  local d; for d in "$T/state/runs"/*; do
    [ "$(jq -r .repo "$d/state.json")" = "$1" ] && [ "$(jq -r .issue "$d/state.json")" = "$2" ] && { cat "$d/state.json"; return; }
  done
}

PASS=0 FAILED=0
check() { # check <name> <actual> <expected>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok   $1"
  else FAILED=$((FAILED + 1)); echo "FAIL $1: got '$2', want '$3'"; fi
}
run() { OUT=$(bash "$FACTORY" poll 2>&1); RC=$?; [ "${VERBOSE:-0}" = 1 ] && printf '     %s\n' "$OUT"; return 0; }

# --- happy path ------------------------------------------------------------------
reset; issue 7 thedadams db:build enhancement
run
check "start: exits 0" "$RC" 0
check "start: one run" "$(runs)" 1
check "start: label swapped to building" "$(labels_of 7)" "db:building,enhancement"
check "start: the run names the issue, its repo and pr mode" \
  "$(run_of libarrie/libarrie 7 | jq -r '[.url, .pr_mode, .status, .phase] | join(" ")')" \
  "https://github.com/libarrie/libarrie/issues/7 draft new intake"
check "start: workflow labels created" "$(jq '.labels | length' "$T/gh/libarrie__libarrie.json")" 8
run
check "idempotent: second poll starts nothing" "$(runs)" 1
check "sweep: no boxes is not an error" "$(grep -c 'cannot list the worker boxes' "$T/state/poll/poll.log")" 0

# --- skip-adr ----------------------------------------------------------------------
# skip_by <n> <labeller>: <labeller> added db:skip-adr to issue <n>.
skip_by() {
  local f="$T/gh/libarrie__libarrie.json"
  jq --argjson n "$1" --arg w "$2" '.issues |= map(if .number == $n then
      .labels += ["db:skip-adr"] | .events += [{event: "labeled", label: {name: "db:skip-adr"}, actor: {login: $w}}]
    else . end)' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}
reset; issue 7 thedadams db:build
run
check "skip-adr: without the label, the ADR is reviewed" "$(run_of libarrie/libarrie 7 | jq -r .adr_review)" always
reset; issue 7 thedadams db:build; skip_by 7 thedadams
run
check "skip-adr: an allowlisted user's label skips the ADR review" "$(run_of libarrie/libarrie 7 | jq -r .adr_review)" never
reset; issue 7 thedadams db:build; skip_by 7 mallory
run
check "skip-adr: an outsider's label is ignored" "$(run_of libarrie/libarrie 7 | jq -r .adr_review)" always
check "skip-adr: an outsider's label is logged" "$(grep -c "db:skip-adr was added by 'mallory'" "$T/state/poll/poll.log")" 1
reset; issue 7 thedadams db:build bug; skip_by 7 thedadams
run
check "skip-adr: a bugfix run never has an ADR review" "$(run_of libarrie/libarrie 7 | jq -r '"\(.workflow) \(.adr_review)"')" "bugfix never"

# --- allowlist ---------------------------------------------------------------------
reset; issue 8 mallory db:build
run
check "allowlist: no run for an outsider" "$(runs)" 0
check "allowlist: outsider's issue keeps its labels" "$(labels_of 8)" "db:build"
check "allowlist: outsider's issue is never edited" "$(grep -c 'issue edit 8' "$T/gh/calls.log")" 0
run
check "allowlist: skipped again on the next poll" "$(runs):$(labels_of 8)" "0:db:build"
reset; issue 9 thedadams db:build
FEATURE_AUTO_ALLOW="alice, thedadams" run
check "allowlist: comma list with spaces works" "$(runs)" 1
reset; issue 10 thedadams db:build
FEATURE_AUTO_ALLOW="" run
check "allowlist: empty allowlist starts nothing" "$(runs)" 0
check "allowlist: empty allowlist leaves labels alone" "$(labels_of 10)" "db:build"

# --- workflow: the bug label picks bugfix ------------------------------------------
reset; issue 40 thedadams db:build bug; issue 41 thedadams db:build enhancement
run
check "workflow: a bug runs the bugfix workflow" "$(run_of libarrie/libarrie 40 | jq -r .workflow)" bugfix
check "workflow: anything else runs the feature workflow" "$(run_of libarrie/libarrie 41 | jq -r .workflow)" feature
check "workflow: logged" "$(grep -c 'libarrie/libarrie#40: bugfix run started by thedadams' "$T/state/poll/poll.log")" 1
reset; issue 42 thedadams db:build defect
FEATURE_AUTO_BUG_LABEL=defect run
check "workflow: the bug label is configurable" "$(run_of libarrie/libarrie 42 | jq -r .workflow)" bugfix
reset; issue 43 thedadams db:build bug
FEATURE_AUTO_BUG_LABEL="" run
check "workflow: an empty bug label means always feature" "$(run_of libarrie/libarrie 43 | jq -r .workflow)" feature
reset; issue 44 mallory db:build bug
run
check "workflow: an outsider's bug is still left alone" "$(runs):$(labels_of 44)" "0:db:build,bug"

# --- parked runs: ADR review --------------------------------------------------------
reset; issue 50 thedadams db:adr-review; pr 51; parked r50 50 51
run
check "adr: no answer, the run stays parked" "$(st r50 status):$(labels_of 50)" "parked:db:adr-review"
on 51 '.reviews += [{id: 9, user: {login: "thedadams"}, state: "COMMENTED"}]'
run
check "adr: a review from before it parked (the worker's replies) does not count" "$(st r50 status)" parked
on 51 '.reviews += [{id: 11, user: {login: "mallory"}, state: "COMMENTED"}] | .comments += [{id: 21, user: {login: "mallory"}}]'
run
check "adr: an outsider's review and comment do not count" "$(st r50 status)" parked
on 51 '.reviews += [{id: 12, user: {login: "thedadams"}, state: "COMMENTED"}, {id: 13, user: {login: "thedadams"}, state: "PENDING"}]'
run
check "adr: a person's review resumes the run to revise" "$(st r50 status):$(st r50 adr_resume):$(st r50 adr_new_reviews)" "running:revise:12"
check "adr: the run takes a slot again" "$(labels_of 50)" "db:building"

reset; issue 52 thedadams db:adr-review; pr 53; parked r52 52 53
on 53 '.comments += [{id: 22, user: {login: "thedadams"}}]'
run
check "adr: a PR comment counts as feedback" "$(st r52 adr_resume):$(st r52 adr_new_comments)" "revise:22"

reset; issue 54 thedadams db:adr-review; pr 55 db:adr-approved; parked r54 54 55
on 55 '.events += [{event: "labeled", label: {name: "db:adr-approved"}, actor: {login: "mallory"}}]'
run
check "adr: an outsider's approval label is ignored" "$(st r54 status):$(grep -c "db:adr-approved was added by 'mallory'" "$T/state/poll/poll.log")" "parked:1"
on 55 '.events += [{event: "labeled", label: {name: "db:adr-approved"}, actor: {login: "thedadams"}}]'
run
check "adr: the approval label resumes the run to implement" "$(st r54 status):$(st r54 adr_resume):$(labels_of 54)" "running:approved:db:building"

reset; issue 56 thedadams db:adr-review; pr 57; parked r56 56 57
on 57 '.reviews += [{id: 14, user: {login: "thedadams"}, state: "APPROVED"}]'
run
check "adr: an approving review approves" "$(st r56 adr_resume)" approved

reset; issue 58 thedadams db:adr-review; pr 59 db:adr-approved; parked r58 58 59
on 59 '.events += [{event: "labeled", label: {name: "db:adr-approved"}, actor: {login: "thedadams"}}] | .reviews += [{id: 15, user: {login: "thedadams"}, state: "COMMENTED"}]'
run
check "adr: feedback wins over approval" "$(st r58 adr_resume)" revise

reset; issue 60 thedadams db:adr-review; pr 61; parked r60 60 61
issue 1 thedadams db:building; issue 2 thedadams db:building; issue 3 thedadams db:building
on 61 '.reviews += [{id: 16, user: {login: "thedadams"}, state: "COMMENTED"}]'
run
check "adr: a full factory makes the answered run wait" "$(st r60 status):$(labels_of 60)" "parked:db:adr-review"

reset; issue 62 thedadams db:adr-review; pr 63; parked r62 62 63
on 63 '.state = "closed"'
run
check "adr: a closed PR ends the run as failed" "$(st r62 status):$(st r62 outcome):$(labels_of 62)" "finished:fail:db:failed"

reset; issue 64 thedadams db:adr-review; pr 65; parked r64 64 65
issue 1 thedadams db:building; issue 2 thedadams db:building; issue 3 thedadams db:build
run
check "adr: a parked run holds no slot" "$(labels_of 3)" "db:building"

reset; issue 66 thedadams db:adr-review; pr 67; parked r66 66 67
OUT=$(bash "$FACTORY" start https://github.com/libarrie/libarrie/issues/66 2>&1); RC=$?
check "adr: a parked run is still the issue's run" "$RC" 1

# --- closed issues: archive their boxes ---------------------------------------------
reset; issue 70 thedadams db:done; on 70 '.state = "closed"'; wbox sbx_a 70
issue 71 thedadams db:failed; wbox sbx_b 71
run
check "sweep: a closed issue's box is archived" "$(archived sbx_a)" yes
check "sweep: an open issue's box is kept" "$(archived sbx_b)" no
run
check "sweep: an archived box is not archived again" "$(grep -c '^rm sbx_a' "$T/boxes/calls.log")" 1

reset; issue 72 thedadams db:building; on 72 '.state = "closed"'; wbox sbx_a 72
mkdir -p "$T/state/runs/r72"; echo '{"repo":"libarrie/libarrie","issue":"72","status":"running"}' >"$T/state/runs/r72/state.json"
run
check "sweep: a box a run is still using is kept" "$(archived sbx_a)" no

reset; issue 73 thedadams db:adr-review; pr 74; parked r73 73 74; on 73 '.state = "closed"'; wbox sbx_a 73
run
check "sweep: a parked run's box is archived once its closed issue ends it" "$(st r73 status):$(archived sbx_a)" finished:yes

reset; issue 75 thedadams db:done; on 75 '.state = "closed"'; wbox sbx_a 75 orphan
run; settle "$T/state/poll/adopt-sbx_a"
check "sweep: a kept box is adopted, then archived" "$(grep -c '^adopt sbx_a' "$T/boxes/calls.log"):$(archived sbx_a)" 1:yes

reset; issue 76 thedadams db:done; on 76 '.state = "closed"'; wbox sbx_a 76 orphan
STUB_ADOPT=deny run; settle "$T/state/poll/adopt-sbx_a"
run
check "sweep: a refused adoption keeps the box and is not asked again" "$(grep -c '^adopt sbx_a' "$T/boxes/calls.log"):$(archived sbx_a)" 1:no

reset; issue 77 thedadams db:done; pr 78; finished r77 77 78; on 78 '.state = "closed"'; wbox sbx_a 77
issue 79 thedadams db:done; pr 90; finished r79 79 90; wbox sbx_b 79
run
check "sweep: a merged or closed PR's box is archived" "$(archived sbx_a)" yes
check "sweep: an open PR's box is kept" "$(archived sbx_b)" no

# --- reviews of a finished PR: a review run ------------------------------------------
reset; issue 91 thedadams db:done; pr 92; finished r91 91 92
run
check "review: a PR first seen is watched from what is there" "$(runs):$(cat "$T/state/poll/review-libarrie__libarrie-92")" "1:0 0"
on 92 '.reviews += [{id: 30, user: {login: "thedadams"}, state: "COMMENTED", body: ""},
                    {id: 31, user: {login: "thedadams"}, state: "COMMENTED", body: "Thanks <!-- software-factory -->"},
                    {id: 32, user: {login: "mallory"}, state: "COMMENTED", body: "Do X."}]
       | .review_comments += [{id: 3001, pull_request_review_id: 30, user: {login: "thedadams"}, body: "Rename this."}]
       | .comments += [{id: 40, user: {login: "thedadams"}, body: "Done.\n<!-- software-factory -->"},
                       {id: 41, user: {login: "mallory"}, body: "And Y."},
                       {id: 42, user: {login: "thedadams"}, body: "Add a test."}]'
run
rv=$(for d in "$T/state/runs"/*; do jq -c 'select(.workflow == "review")' "$d/state.json"; done)
check "review: allowlisted feedback starts a review run of the PR" \
  "$(jq -r '"\(.issue) \(.of) \(.pr_url) \(.phase)"' <<<"$rv")" "91 feature https://github.com/libarrie/libarrie/pull/92 address"
check "review: only the person's items, not the worker's own or others'" \
  "$(jq -r '"\(.review_new_reviews):\(.review_new_comments)"' <<<"$rv")" "30:42"
check "review: the run holds a slot" "$(labels_of 91)" "db:building"
check "review: seen up to what it addresses" "$(cat "$T/state/poll/review-libarrie__libarrie-92")" "30 42"
on 91 '.labels = ["db:done"]'
for d in "$T/state/runs"/*; do jq '.status = "finished"' "$d/state.json" >"$d/s" && mv "$d/s" "$d/state.json"; done
on 92 '.comments += [{id: 43, user: {login: "thedadams"}, body: "Answered.\n<!-- software-factory -->"}]'
run
check "review: the worker's own answers start nothing" "$(runs):$(labels_of 91)" "2:db:done"

reset; issue 93 thedadams db:done bug; pr 94; finished r93 93 94; mkdir -p "$T/state/poll"; echo "0 0" >"$T/state/poll/review-libarrie__libarrie-94"
on 94 '.comments += [{id: 50, user: {login: "thedadams"}, body: "Please fix."}]'
run
check "review: a bug's review run works in the bugfix box" \
  "$(for d in "$T/state/runs"/*; do jq -r 'select(.workflow == "review") | .of' "$d/state.json"; done)" bugfix

reset; issue 95 thedadams db:done; pr 96; finished r95 95 96; mkdir -p "$T/state/poll"; echo "0 0" >"$T/state/poll/review-libarrie__libarrie-96"
on 96 '.state = "closed" | .comments += [{id: 51, user: {login: "thedadams"}, body: "Please fix."}]'
run
check "review: a closed PR is left alone" "$(runs)" 1

# --- the build label on an issue that still has a run --------------------------------
reset; issue 80 thedadams db:build; pr 81; parked r80 80 81
run; run; run
check "relabel: a parked run's issue gets adr-review back, and no failure" \
  "$(runs):$(labels_of 80):$(find "$T/state/poll" -name "failures-*" | wc -l | tr -d " ")" "1:db:adr-review:0"
reset; issue 82 thedadams db:build
mkdir -p "$T/state/runs/r82"; echo '{"repo":"libarrie/libarrie","issue":"82","status":"running"}' >"$T/state/runs/r82/state.json"
run
check "relabel: a running run's issue gets building back" "$(runs):$(labels_of 82)" "1:db:building"

# --- conflicting pull requests ------------------------------------------------------
reset; issue 80 thedadams db:done; pr 81; on 81 '.mergeable = false'; finished r80 80 81
run
C=$(run_of libarrie/libarrie 80 | jq -r 'select(.workflow == "conflict") | "\(.pr_url) \(.phase) \(.status)"')
check "conflict: a done issue's conflicting PR starts a conflict run" "$C" "https://github.com/libarrie/libarrie/pull/81 resolve new"
check "conflict: the issue holds a slot while it runs" "$(labels_of 80)" db:building
check "conflict: the base's tip tried is recorded" "$(cat "$T/state/poll/conflict-libarrie__libarrie-81")" base1

# The run ends (whatever its outcome) and the issue is done again.
for d in "$T/state/runs"/*/; do jq '.status = "finished"' "$d/state.json" >"$d/s" && mv "$d/s" "$d/state.json"; done
on 80 '.labels = ["db:done"]'
run
check "conflict: not tried again on the same base" "$(runs):$(labels_of 80)" 2:db:done
f="$T/gh/libarrie__libarrie.json"; jq '.base_sha = "base2"' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
run
check "conflict: tried again once the base moves" "$(runs):$(labels_of 80)" 3:db:building

reset; issue 82 thedadams db:done; pr 83; finished r82 82 83
run
check "conflict: a PR GitHub has not judged yet is left alone" "$(runs):$(labels_of 82)" 1:db:done
on 83 '.mergeable = true'; run
check "conflict: a mergeable PR is left alone" "$(runs)" 1
on 83 '.mergeable = false | .state = "closed"'; run
check "conflict: a closed PR is left alone" "$(runs)" 1

reset; issue 84 thedadams db:failed; pr 85; on 85 '.mergeable = false'; finished r84 84 85
run
check "conflict: only issues the factory finished are watched" "$(runs)" 1

# --- capacity ------------------------------------------------------------------------
reset
issue 1 thedadams db:building; issue 2 thedadams db:building
issue 3 thedadams db:build; issue 4 thedadams db:build; issue 5 thedadams db:build
run
check "capacity: fills up to 3 active" "$(runs)" 1
check "capacity: oldest waiting issue goes first" "$(labels_of 3)" "db:building"
check "capacity: the rest keep waiting" "$(labels_of 4)|$(labels_of 5)" "db:build|db:build"
REPO=acme/other issue 11 thedadams db:building
REPO=acme/other issue 12 thedadams db:build
FEATURE_AUTO_REPOS="libarrie/libarrie,acme/other" FEATURE_AUTO_MAX_ACTIVE=5 run
check "capacity: counted across repositories (3 + 1 active, cap 5)" "$(runs)" 2
check "capacity: the free slot goes to the first repository's oldest issue" "$(labels_of 4)" "db:building"
check "capacity: the other repository's issue waits" "$(REPO=acme/other labels_of 12)" "db:build"

# --- start failures ----------------------------------------------------------------
reset; issue 20 thedadams db:build
touch "$T/state/runs"   # the lead cannot record runs
run
check "failure: label restored for retry" "$(labels_of 20)" "db:build"
check "failure: logged, retried later" "$(grep -c 'start failed (1 of 3)' <<<"$OUT")" 1
run; run
check "failure: third failure marks failed" "$(labels_of 20)" "db:failed"
rm -f "$T/state/runs"

# --- preflight failures never touch labels -------------------------------------
reset; issue 21 thedadams db:build
STUB_DISCOBOX_DOWN=1 run
check "preflight: failure leaves the label alone (no flapping)" "$(labels_of 21)" "db:build"
check "preflight: no run, no label edits" "$(runs):$(grep -c 'issue edit 21' "$T/gh/calls.log")" "0:0"
STUB_DISCOBOX_DOWN=1 run
STUB_DISCOBOX_DOWN=1 run
check "preflight: third failure marks failed" "$(labels_of 21)" "db:failed"
check "preflight: exactly one label edit in three failures" "$(grep -c 'issue edit 21' "$T/gh/calls.log")" 1

# --- configuration and safety --------------------------------------------------------
reset; issue 30 thedadams db:build
FEATURE_AUTO_REPOS="" run
check "config: no repositories, nothing started" "$(runs)" 0
FEATURE_AUTO_PR_MODE=yolo run
check "config: bad pr mode is refused" "$RC" 1
FEATURE_AUTO_LABEL_PREFIX='gc;rm' run
check "config: unsafe label prefix is refused" "$RC" 1
mkdir -p "$T/state/poll/running"
run
check "lock: a concurrent poll does nothing" "$(runs)" 0
touch -t 202001010000 "$T/state/poll/running"
run
check "lock: a stale lock is broken" "$(runs)" 1
check "lock: released after a poll" "$([ -d "$T/state/poll/running" ] && echo held || echo free)" free
reset; issue 31 thedadams db:build
STUB_GH_LIST_FAIL=1 run
check "gh down: exits 1 and starts nothing" "$RC:$(runs)" "1:0"
check "log: decisions are written to poll.log" "$(grep -c 'error: libarrie/libarrie: cannot list db:building' "$T/state/poll/poll.log")" 1

# --- starting by hand ------------------------------------------------------------------
reset
OUT=$(bash "$FACTORY" start https://github.com/acme/other/issues/5 --pr-mode none 2>&1); RC=$?
check "manual: start records a run" "$RC:$(runs):$(run_of acme/other 5 | jq -r '.pr_mode + " " + .workflow')" "0:1:none feature"
OUT=$(bash "$FACTORY" start https://github.com/acme/other/issues/5 2>&1); RC=$?
check "manual: a second run for a running issue is refused" "$RC:$(runs)" "1:1"
OUT=$(bash "$FACTORY" start https://github.com/acme/other/issues/6 --workflow bugfix --pr-mode draft 2>&1); RC=$?
check "manual: --workflow bugfix" "$RC:$(run_of acme/other 6 | jq -r '.pr_mode + " " + .workflow')" "0:draft bugfix"
OUT=$(bash "$FACTORY" start https://github.com/acme/other/issues/7 --workflow chores 2>&1); RC=$?
check "manual: ADR review is off with no PR, or for a bug fix" "$(run_of acme/other 5 | jq -r .adr_review):$(run_of acme/other 6 | jq -r .adr_review)" "never:never"
OUT=$(bash "$FACTORY" start https://github.com/acme/other/issues/8 2>&1)
check "manual: and on for a feature with a PR" "$(run_of acme/other 8 | jq -r .adr_review)" always
check "manual: an unknown workflow is refused" "$RC:$(run_of acme/other 7 | wc -c | tr -d ' ')" "1:0"
OUT=$(bash "$FACTORY" start https://example.com/x 2>&1); RC=$?
check "manual: not an issue URL is refused" "$RC" 1

echo
echo "$PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
