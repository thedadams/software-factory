#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Bugfix: the reproduction is written down, and its script shows the bug on
# the untouched base (exit 1). Passing records the reproduction's hash,
# which freezes it for the fix gates.
repro=$(require_file feature.repro.notes_path) || exit
require_headings "$repro" "Steps" "Expected" "Actual" "Script"
work=$(root_meta feature.work_dir)
base=$(root_meta feature.base_branch)
[ -n "$work" ] && [ -d "$work" ] || fail "feature.work_dir is missing: '$work'"
[ -n "$base" ] || fail "feature.base_branch is not set"
vcs_require_pristine "$work" "$base"
run_repro reproduce present
