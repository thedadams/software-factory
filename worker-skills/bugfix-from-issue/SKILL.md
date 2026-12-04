---
name: bugfix-from-issue
description: Run one phase of the bugfix-from-issue workflow in this worker box (intake, workspace, reproduce, plan, design-revise, fix, code-fix, publish, report). Use whenever the factory's lead sends "Use the bugfix-from-issue skill, phase <name>". The lead drives the phases and checks each one; do only the phase you were given.
---

# bugfix-from-issue: one phase at a time

This box was created by the software factory's lead box to fix one bug
reported in a GitHub issue. The lead drives the run. It sends you one phase
at a time:

> Use the bugfix-from-issue skill, phase `<phase>` (attempt N of M).

Do that phase, following `phases/<phase>.md` beside this file, then end your
turn. The lead runs a check after your turn; you do not decide whether the
phase passed. Never start the next phase on your own, and never ask the
person questions you could record instead: the lead is not watching the
chat.

The phases, in order: intake, workspace, reproduce, plan, design-revise
(after each plan review round), fix, code-fix (after each code review
round), publish, and report.

## The rule of the fix

Fix the bug with the simplest change that makes it go away for good:

- Touch as few lines and as few files as the fix needs. No refactoring,
  renaming, reformatting, or tidying beside the fix, however tempting.
- Fix the cause, not the symptom. A guard that hides the wrong value is not
  a fix when the cause is one line away.
- **The one exception:** when the bug comes from a design flaw or an
  architectural problem, so that a small fix would only paper over it and
  the same class of bug would come back, fixing the flaw is what matters.
  Then the change may be as large as the flaw demands, and no larger. The
  plan phase decides which case this is, records it as
  `feature.fix.classification` (`minimal` or `design_flaw`), and argues
  it; the reviewers hold the fix to it.

Every fix comes with a regression test that fails without the fix, and the
reproduction from the reproduce phase must no longer show the bug.

## Where things are

- **The run directory**, `RUN_DIR=$HOME/feature-run`, holds everything the
  run produces (intake, reproduction, plan, reviews, logs) and `run.json`,
  the run's shared state. It is outside the clone, so nothing there can be
  committed. The keys keep the `feature.*` names the checks read, even in
  this workflow.
- **The reproduction** lives in `$RUN_DIR/repro/`: `repro.sh` and any
  files it needs. Once the reproduce phase's check confirms it, it is
  frozen. The lead keeps its fingerprint, and the fix checks refuse a
  reproduction that changed.
- **The clone** of the repository is the box's primary source:

  ```sh
  WORK=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json)
  ```

- **`run-state`**, beside this file, reads and writes `run.json`. The
  phase files write it as `rs`, short for
  `bash "<this skill's directory>/run-state"` (run with bash, so it works
  even if the copy lost its executable bit). Define the function at the
  top of each command that uses it, since a shell function does not
  outlive one command:

  ```sh
  rs() { bash "<this skill's directory>/run-state" "$@"; }
  rs get feature.plan_path
  rs set feature.branch=fix/12-crash-on-empty feature.base_branch=main
  rs show
  ```

  Quote values that hold spaces.
- **The launch settings** are in the box's environment, and intake copies
  them into `run.json`: `FEATURE_ISSUE_URL`, `FEATURE_REQUIRED_LABELS`,
  `FEATURE_BASE_BRANCH`, `FEATURE_VERIFY_COMMAND`, `FEATURE_PR_MODE`,
  `FEATURE_ISSUE_COMMENTS`, `FEATURE_VCS`.
- **GitHub** is `gh`, with `GH_TOKEN` bound to this box for this repository
  only. If a command says it is unauthenticated in a shell that started
  before the binding arrived, run `eval "$(discobox-access env)"` first.

## Ending a phase

Every phase ends by recording its own result, then ending your turn:

```sh
rs set feature.step.<phase>=pass
```

Record `fail` only where the phase file says to (a stop, not a mistake), and
set `feature.stop_reason` with it. A failed phase stops the run.

## When a person must decide

Nobody is watching this box. If you cannot go on without a person's
decision (which of two behaviors is the correct one, missing access, a bug
you cannot reproduce from what the issue says), do not ask in the chat.
Stop the phase and put the question on record, so it reaches the issue:

```sh
rs set "feature.needs_human=<the question, and the options you see>" \
  "feature.stop_reason=needs-human: <one line>" feature.step.<phase>=fail
```

Then end your turn. The report phase asks the question in a comment of
its own on the issue, the lead labels the issue `needs-info`, and stops
this box. When someone answers on
the issue and labels it to build again, the run starts over in this same
box, and intake reads their answer.

A question you put to the chat instead stays on screen for 30 minutes; if
nobody answers it in the box by then, the lead takes it to the issue the
same way and stops the box.

## Attempts and feedback

When the lead's message says attempt 2 or later, the check rejected your
last attempt. Its complaint is in
`$RUN_DIR/feedback/<phase>-<previous attempt>.txt`. Read it first and fix
exactly what it says; keep the rest.

## Rules for every phase

- Use only the version control tool in `feature.vcs` (`jj` or `git`).
- Never push, merge, or touch the base branch, except where the publish
  phase says to push the run's own branch.
- Never ask the person. Record open questions in the run's files.
- Never hardcode or print a secret. The values in this box are sentinels.
