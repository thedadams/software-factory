#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# The clone is on the run's branch, belongs to the right VCS, the base is
# known, and the push remote is set (to feature.push_repo on GitHub).
work=$(root_meta feature.work_dir)
branch=$(root_meta feature.branch)
base=$(root_meta feature.base_branch)
[ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing: '$work'"
[ -n "$branch" ] || fail "feature.branch is not set"
[ -n "$base" ] || fail "feature.base_branch is not set"
[ -n "$(root_meta feature.verify_command)" ] || fail "feature.verify_command is not set"
push_repo=$(root_meta feature.push_repo)
[ -n "$push_repo" ] || fail "feature.push_repo is not set"
if [ "$(vcs)" = jj ]; then
  push_url=$(jj_q "$work" git remote list 2>/dev/null | awk '$1 == "push" { print $2 }')
else
  push_url=$(git -C "$work" remote get-url push 2>/dev/null)
fi
[ -n "$push_url" ] || fail "there is no 'push' remote; add it: https://github.com/$push_repo.git"
case "$push_url" in
  *github.com[:/]*)
    case "${push_url%.git}" in
      *github.com[:/]"$push_repo") ;;
      *) fail "the 'push' remote is $push_url, but feature.push_repo is $push_repo" ;;
    esac ;;
esac
if [ "$(vcs)" = jj ]; then
  command -v jj >/dev/null 2>&1 || infra "feature.vcs is jj but jj is not on PATH"
  out=$(jj_q "$work" workspace root 2>&1) || fail "$work is not a jj workspace root: $out"
  jj_q "$work" log --no-graph -r "$base@origin" -T '""' >/dev/null 2>&1 || fail "$base@origin does not exist; run jj git fetch"
  echo "workspace ready (jj): $work for $branch (base $base@origin)"
else
  head=$(git -C "$work" rev-parse --abbrev-ref HEAD 2>&1) || fail "$work is not a git checkout: $head"
  [ "$head" = "$branch" ] || fail "the clone is on '$head', expected '$branch'"
  git -C "$work" rev-parse --verify --quiet "origin/$base" >/dev/null || fail "origin/$base does not exist"
  echo "workspace ready (git): $work on $branch (base $base)"
fi
