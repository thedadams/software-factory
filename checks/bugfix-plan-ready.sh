#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Bugfix: the plan names the root cause, says whether the fix is minimal or
# corrects a design flaw, and has every section the reviewers rely on.
plan=$(require_file feature.plan_path) || exit
require_headings "$plan" "Bug" "Root cause" "Classification" "Fix" "Alternatives considered" "Test plan" "Security considerations" "Risks" "Out of scope"
case "$(root_meta feature.fix.classification)" in
  minimal|design_flaw) ;;
  *) fail "feature.fix.classification must be minimal or design_flaw, got '$(root_meta feature.fix.classification)'" ;;
esac
echo "plan ready: $plan ($(root_meta feature.fix.classification))"
