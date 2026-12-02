#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# The plan exists and has every section reviewers rely on.
plan=$(require_file feature.plan_path) || exit
require_headings "$plan" "Problem" "Acceptance criteria" "Approach" "Changes" "Alternatives considered" "Test plan" "Security considerations" "Risks" "Out of scope"
if [ "$ADR_REVIEW" = always ]; then
  adr=$(require_file feature.adr_path) || exit
  require_headings "$adr" "Context" "Decision" "Alternatives" "Consequences"
  adr_repo_file >/dev/null || exit
  echo "ADR ready: $adr (for $(root_meta feature.adr.repo_path))"
fi
echo "plan ready: $plan"
