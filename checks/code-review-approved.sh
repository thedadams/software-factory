#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Pass when no code review in this round has open blocker or major findings
# AND the build still verifies. Jev judges each review.
run_dir=$(root_meta feature.run_dir)
judge_review_round "$run_dir/code-review" feature.code_review.verdict approved changes_required \
  correctness design tests security
require_adr_unchanged
run_verify code-review
