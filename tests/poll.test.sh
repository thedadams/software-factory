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
  "api repos/"*)
    path=${2#repos/}; repo=${path%%/issues/*}; rest=${path#*/issues/}; num=${rest%%/*}
    jq -c --argjson n "$num" '.issues[] | select(.number == $n) | .events' "$(db "$repo")" \
      | jq -r "$(jqarg "$@")" ;;
  *) echo "stub gh: unsupported: $*" >&2; exit 2 ;;
esac
EOF

# --- stub discobox ---------------------------------------------------------------
# STUB_DISCOBOX_DOWN=1: the lead has no API access (the preflight fails).
cat >"$T/bin/discobox" <<'EOF'
#!/usr/bin/env bash
[ "${STUB_DISCOBOX_DOWN:-0}" = 1 ] && { echo "discobox: API access is off for this discobox" >&2; exit 1; }
[ "$1" = ls ] && exit 0
echo "stub discobox: unsupported: $*" >&2; exit 2
EOF
chmod +x "$T/bin/gh" "$T/bin/discobox"

export PATH="$T/bin:$PATH" STUB_GH="$T/gh" FACTORY_STATE="$T/state" FACTORY_ENV=/dev/null \
  FEATURE_AUTO_REPOS=libarrie/libarrie FEATURE_AUTO_ALLOW=thedadams FEATURE_AUTO_MAX_ACTIVE=3 \
  FEATURE_AUTO_PR_MODE=draft

# issue <n> <labeller> <labels...>: an open issue whose last db:build label
# event was by <labeller>.
reset() { for r in libarrie__libarrie acme__other; do echo '{"labels":[],"issues":[]}' >"$T/gh/$r.json"; done; rm -rf "$T/state"; mkdir -p "$T/state"; : >"$T/gh/calls.log"; }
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
check "start: workflow labels created" "$(jq '.labels | length' "$T/gh/libarrie__libarrie.json")" 5
run
check "idempotent: second poll starts nothing" "$(runs)" 1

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
check "manual: an unknown workflow is refused" "$RC:$(run_of acme/other 7 | wc -c | tr -d ' ')" "1:0"
OUT=$(bash "$FACTORY" start https://example.com/x 2>&1); RC=$?
check "manual: not an issue URL is refused" "$RC" 1

echo
echo "$PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
