#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# A review run's address phase: every item of the person's review is
# answered by its id in <run_dir>/pr-review/<run>/response.md, the clone is
# committed, and it passes verify.
run_dir=$(root_meta feature.run_dir) rid=$(root_meta feature.review.run)
[ -n "$rid" ] || fail "feature.review.run is not set; the lead sets it with the feedback"
dir="$run_dir/pr-review/$rid"
[ -f "$dir/ids.txt" ] || fail "no feedback at $dir; is feature.run_dir ($run_dir) \$HOME/feature-run?"
response="$dir/response.md"
[ -s "$response" ] || fail "no answers at $response"
missing=()
while read -r kind id; do
  [ -n "$id" ] || continue
  grep -qw -- "$id" "$response" || missing+=("$kind $id")
done <"$dir/ids.txt"
[ ${#missing[@]} -eq 0 ] || fail "response.md answers nothing for: ${missing[*]}; answer each by its id"
work=$(root_meta feature.work_dir) base=$(root_meta feature.base_branch) branch=$(root_meta feature.branch)
[ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing or not a directory: '$work'"
vcs_require_committed "$work" "$base" "$branch" >/dev/null || exit $?
run_verify address
