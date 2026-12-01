#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Open only for ready_to_build. The run lock of the Gas City version is gone:
# the lead never starts a second box for an issue that already has one.
verdict=$(root_meta feature.intake.verdict)
[ "$verdict" = ready_to_build ] || fail "intake verdict is '$verdict'; the run stops here ($(root_meta feature.stop_reason))"
echo "gate open for $ROOT_ID"
