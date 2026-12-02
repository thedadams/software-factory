#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# Intake is done when it recorded a known verdict and wrote intake.md.
verdict=$(root_meta feature.intake.verdict)
case "$verdict" in
  ready_to_build|needs_info|not_a_feature|not_a_bug|duplicate|already_implemented|already_fixed|too_large|security_sensitive|wrong_repo|missing_label|closed) ;;
  "") fail "feature.intake.verdict is not recorded in $RUN_STATE" ;;
  *) fail "unknown feature.intake.verdict '$verdict'" ;;
esac
case "$(root_meta feature.vcs)" in
  jj|git) ;;
  *) fail "feature.vcs must be jj or git, got '$(root_meta feature.vcs)'" ;;
esac
run_dir=$(root_meta feature.run_dir)
[ -n "$run_dir" ] && [ -d "$run_dir" ] || fail "feature.run_dir is missing: '$run_dir'"
intake=$(require_file feature.intake.path) || exit
require_headings "$intake" "Verdict" "Summary" "Acceptance criteria" "Open questions"

# Consistency: "ready to build" with blocking open questions is a guess.
if [ "$verdict" = ready_to_build ]; then
  state=$(judge_state "intake=$intake") || fail "cannot read $intake"
  read -r blocked by p <<<"$(judge_noul \
    "This is an issue intake (a feature to build or a bug to fix) marked ready to build. Decide whether its Open questions section still holds questions that must be answered before anyone could build it without guessing." \
    "Open questions lists at least one unanswered question about required behavior, scope, or acceptance." \
    "Open questions is None, or lists only nice-to-know items that do not block building." \
    "$state")"
  set_root_meta "feature.intake.consistency=$blocked:$by:$p"
  [ "$blocked" = yes ] && fail "verdict is ready_to_build but intake.md has blocking open questions (judged by $by, p=$p): resolve them from the issue, or choose needs_info"
fi
echo "intake recorded: $verdict (vcs $(root_meta feature.vcs))"
