#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Bugfix: pass when no plan review in this round has open blocker or major
# findings. Jev judges each review; the reviser never grades its own work.
require_file feature.plan_path >/dev/null || exit
run_dir=$(root_meta feature.run_dir)
judge_review_round "$run_dir/design-review" feature.design_review.verdict approved iterate \
  rootcause testing security
