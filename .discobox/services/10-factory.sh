#!/bin/bash
#---
# name: Software factory
# description: Polls GitHub for build-labelled issues and drives one worker box per run (bin/factory serve)
#---

# Discobox starts this at the lead box's boot and draws it as its own pane,
# with its output recorded. A service that exits stays exited, so the loop
# never exits on its own; it only sleeps and retries.
set -uo pipefail
# The lead box's source is this repository.
src=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json 2>/dev/null)
cd "${src:-$(dirname "$0")/../..}" || exit 1
# Brief the box's Claude session, the manager. Claude Code reads CLAUDE.md
# from the parent directories too; there it stays out of this repository.
ln -sfn "$PWD/manager.md" ../CLAUDE.md 2>/dev/null
exec bin/factory serve
