#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# The ADR is committed at feature.adr.repo_path exactly as the design
# reviewers last saw it in <run_dir>/adr.md, pushed, and in a draft PR.
# Passing records its hash, which the lead keeps for the approval.
adr=$(require_file feature.adr_path) || exit
file=$(adr_repo_file) || exit
[ -f "$file" ] || fail "the ADR is not in the clone at $file"
cmp -s "$adr" "$file" || fail "the ADR in the clone ($file) differs from the reviewed one ($adr); copy it over unchanged"
work=$(root_meta feature.work_dir) base=$(root_meta feature.base_branch) branch=$(root_meta feature.branch)
head=$(vcs_require_committed "$work" "$base" "$branch") || exit $?
if [ "$(vcs)" = jj ]; then
  remote=$(jj_q "$work" log --no-graph -r "$branch@push" -T 'commit_id' 2>/dev/null)
else
  remote=$(git -C "$work" rev-parse --verify --quiet "refs/remotes/push/$branch")
fi
[ "$remote" = "$head" ] || fail "$branch is not pushed: the push remote has '${remote:-nothing}', the clone has $head"
url=$(root_meta feature.pr_url)
case "$url" in
  https://github.com/*/pull/[0-9]*) ;;
  "") fail "feature.pr_url is not recorded in $RUN_STATE" ;;
  *) fail "feature.pr_url is not a pull request URL: '$url'" ;;
esac
set_root_meta "feature.adr.sha256=$(file_sum "$file")"
echo "ADR published for review: $file in $url"
