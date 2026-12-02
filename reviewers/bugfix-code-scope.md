# Code review: the size of the fix

Review the branch's changes against the base. With `feature.vcs`:

- jj: `jj -R <feature.work_dir> diff --git --from '<feature.base_branch>@origin' --to @`
  and `jj -R <feature.work_dir> log -r '<feature.base_branch>@origin..@'`
- git: `git -C <feature.work_dir> diff origin/<feature.base_branch>...HEAD`
  and `git log` for the same range

Read surrounding code as needed.

The rule for this fix: the simplest change possible, touching as few lines
and files as needed. The one exception is a bug caused by a design flaw or
an architectural problem, where fixing the flaw is what matters. The plan's
`feature.fix.classification` says which applies; its `## Classification`
argues it.

- For `minimal`: list every file and hunk the bug does not need, such as
  refactors, renames, reformatting, cleanups, unrelated improvements,
  speculative guards, or new abstractions. Each is a finding; several, or
  one large one, is major. Could the same fix be made with fewer lines or
  files?
- For `design_flaw`: does the change actually correct the flaw the plan
  names, everywhere the plan says it shows? A partial correction that
  leaves the flaw in place is major. Is anything changed beyond the flaw?
- Either way: is the change consistent with the codebase's patterns,
  naming, and error handling, and free of dead code, debug output, and
  stray TODOs?
- Is the history clean: the fix and its test together, with no "wip" or
  "address review" commits?

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.intake.path`, `feature.repro.notes_path`,
`feature.repro.path`, `feature.fix.classification`, `feature.conventions`
and the rest. This run fixes a bug. `A` is the attempt number the lead gave
you below.

Write your review to `<feature.run_dir>/code-review/attempt-<A>/scope.md`. Create
the directory if needed. Never edit source files, the plan, the
reproduction, `run.json`, or another reviewer's file.

## Output

Use these sections:

- `## Verdict`: exactly `approved` or `changes_required`.
- `## Findings`: one bullet per finding, tagged `[blocker]`, `[major]`,
  or `[minor]`, with a file:line or plan section and a concrete reason.
- `## Required changes`: what must change for `approved`. Write `None` when
  approving.

Use `changes_required` only when there is at least one blocker or major finding.
Minor findings never block approval.

The verdict is your output. The lead's check reads your file and judges it
independently, so make the findings speak for themselves. When the file is
written, stop.
