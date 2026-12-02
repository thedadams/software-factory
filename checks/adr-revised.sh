#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# The worker answered every review and comment from the person's latest
# round, in <run_dir>/adr-review/round-<n>/response.md, and kept the ADR's
# sections.
run_dir=$(root_meta feature.run_dir)
round=$(root_meta feature.adr.round)
[ -n "$round" ] || fail "feature.adr.round is not set; the lead sets it with the feedback"
dir="$run_dir/adr-review/round-$round"
[ -f "$dir/feedback.md" ] || fail "no feedback at $dir/feedback.md"
response="$dir/response.md"
[ -s "$response" ] || fail "no answers at $response"
missing=()
while read -r kind id; do
  [ -n "$id" ] || continue
  grep -qw -- "$id" "$response" || missing+=("$kind $id")
done <"$dir/ids.txt"
[ ${#missing[@]} -eq 0 ] || fail "response.md answers nothing for: ${missing[*]}; answer each by its id"
adr=$(require_file feature.adr_path) || exit
require_headings "$adr" "Context" "Decision" "Alternatives" "Consequences"
echo "ADR round $round answered: $response"
