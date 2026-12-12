#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# The gate for a conflict run's resolve phase: the pushed branch is rebased
# onto the base branch's current tip, and it passes verify. The
# clone is a git repository (jj colocated), so git reads it either way.
work=$(root_meta feature.work_dir) base=$(root_meta feature.base_branch) branch=$(root_meta feature.branch)
[ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing or not a directory: '$work'"
[ -n "$base" ] || fail "feature.base_branch is empty"
[ -n "$branch" ] || fail "feature.branch is empty"
head=$(vcs_require_committed "$work" "$base" "$branch") || exit $?

out=$(git -C "$work" ls-remote origin "refs/heads/$base" 2>&1) || fail "cannot read $base on origin from $work: $out"
tip=$(cut -f1 <<<"$out")
[ -n "$tip" ] || fail "origin has no branch $base"
git -C "$work" merge-base --is-ancestor "$tip" "$head" 2>/dev/null \
  || fail "the branch is not on $base's current tip ${tip:0:12}; fetch $base and rebase onto it"
merges=$(git -C "$work" rev-list --merges "$tip..$head" 2>&1) || fail "cannot list the branch's commits: $merges"
[ -z "$merges" ] || fail "the branch has merge commits on top of $base; rebase instead: $(head -c 120 <<<"$merges" | tr '\n' ' ')"
out=$(git -C "$work" ls-remote push "refs/heads/$branch" 2>&1) || fail "cannot read the 'push' remote from $work: $out"
pushed=$(cut -f1 <<<"$out")
[ "$pushed" = "$head" ] || fail "the 'push' remote has $branch at '${pushed:-nothing}', not the tip ${head:0:12}; push it (with a lease, never a plain --force)"

# Rebased commits are new commits: FEATURE_VERIFY_EACH_COMMIT applies as
# it did when the branch was built.
run_verify resolve
