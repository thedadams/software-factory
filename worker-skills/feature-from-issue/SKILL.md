---
name: feature-from-issue
description: Run one phase of the feature-from-issue workflow in this worker box (intake, workspace, plan, design-revise, adr-publish, adr-revise, implement, code-fix, publish, report; resolve in a conflict run; address, code-fix and respond in a review run). Use whenever the factory's lead sends "Use the feature-from-issue skill, phase <name>". The lead drives the phases and checks each one; do only the phase you were given.
---

# feature-from-issue: one phase at a time

This box was created by the software factory's lead box to implement one
GitHub issue. The lead drives the run. It sends you one phase at a time:

> Use the feature-from-issue skill, phase `<phase>` (attempt N of M).

Do that phase, following `phases/<phase>.md` beside this file, then end your
turn. The lead runs a check after your turn; you do not decide whether the
phase passed. Never start the next phase on your own, and never ask the
person questions you could record instead: the lead is not watching the
chat.

The phases, in order: intake, workspace, plan, design-revise (after each
plan review round), then, when ADR review is on, adr-publish and, after
each round of a person's review, adr-revise; then implement, code-fix
(after each code review round), publish, and report.

A conflict run is different: the lead sends only `resolve`, to rebase a
pull request the factory opened earlier onto its base branch, once that PR
conflicts with it.

So is a review run, which addresses a person's review of a pull request the
factory opened earlier: `address`, then `code-fix` after each code review
round, then `respond`.

## The ADR and the person who reviews it

When `$FEATURE_ADR_REVIEW` is `always`, the plan phase also writes an
architecture decision record. After the design reviewers approve the plan,
adr-publish commits the ADR and opens a draft PR, and the lead stops this
box until a person reviews it there. Their comments come back to you in
adr-revise; the revised ADR goes through the design reviewers again and
back to them, until they approve it. Then implement builds exactly what the
ADR says. This is where the person and you get aligned, so write the ADR
for them: plainly, with the decisions that matter up front, and answer
their comments directly.

## Where things are

- **The run directory**, `RUN_DIR=$HOME/feature-run`, holds everything the
  run produces (intake, plan, reviews, logs) and `run.json`, the run's
  shared state. It is outside the clone, so nothing there can be committed.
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
  rs set feature.branch=feature/12-add-export feature.base_branch=main
  rs show
  ```

  Quote values that hold spaces. Keys keep the `feature.*` names the checks
  read.
- **The launch settings** are in the box's environment, and intake copies
  them into `run.json`: `FEATURE_ISSUE_URL`, `FEATURE_REQUIRED_LABELS`,
  `FEATURE_BASE_BRANCH`, `FEATURE_VERIFY_COMMAND`, `FEATURE_PR_MODE`,
  `FEATURE_ISSUE_COMMENTS`, `FEATURE_VCS`, and `FEATURE_ADR_REVIEW`
  (`always` or `never`).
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
decision (a product choice with two defensible answers, missing access, a
contradiction in the issue), do not ask in the chat. Stop the phase and put
the question on record, so it reaches the issue:

```sh
rs set "feature.needs_human=<the question, and the options you see>" \
  "feature.stop_reason=needs-human: <one line>" feature.step.<phase>=fail
```

Then end your turn. The report phase asks the question in a comment of
its own on the issue, the lead labels the issue `needs-info`, and stops
this box. When someone answers on
the issue and labels it to build again, the run starts over in this same
box, and intake reads their answer.

A question you put to the chat instead stays on screen until a person
answers it in the box, however long that takes.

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
