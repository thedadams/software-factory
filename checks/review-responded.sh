#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# A review run's respond phase: the reviewed branch is pushed. The answers
# on the PR are the worker's to post; nothing here can read them.
work=$(root_meta feature.work_dir) base=$(root_meta feature.base_branch) branch=$(root_meta feature.branch)
[ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing or not a directory: '$work'"
head=$(vcs_require_committed "$work" "$base" "$branch") || exit $?
out=$(git -C "$work" ls-remote push "refs/heads/$branch" 2>&1) || fail "cannot read the 'push' remote from $work: $out"
pushed=$(cut -f1 <<<"$out")
[ "$pushed" = "$head" ] || fail "the 'push' remote has $branch at '${pushed:-nothing}', not the tip ${head:0:12}; push it"
echo "review answered; $branch pushed at ${head:0:12}"
