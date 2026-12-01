#!/usr/bin/env bash
# The lead streams lib.sh and this file into the worker box as one script
# (lib/box.sh run_check), so lib.sh is already loaded there. Run directly,
# as the tests do, it loads lib.sh from beside it.
[ "${FEATURE_LIB_LOADED:-}" = 1 ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_root

# New: the Gas City publish step had no check, because closing its bead was
# the signal. Here the end of the agent's turn is the only signal, so check
# that it recorded the PR.
url=$(root_meta feature.pr_url)
case "$url" in
  https://github.com/*/pull/[0-9]*) echo "published: $url" ;;
  "") fail "feature.pr_url is not recorded in $RUN_STATE" ;;
  *) fail "feature.pr_url is not a pull request URL: '$url'" ;;
esac
