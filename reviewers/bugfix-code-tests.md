# Code review: the regression test

Review the branch's changes against the base. With `feature.vcs`:

- jj: `jj -R <feature.work_dir> diff --git --from '<feature.base_branch>@origin' --to @`
  and `jj -R <feature.work_dir> log -r '<feature.base_branch>@origin..@'`
- git: `git -C <feature.work_dir> diff origin/<feature.base_branch>...HEAD`
  and `git log` for the same range

Read surrounding code as needed.

Also read `feature.plan_path` (`## Test plan`), and `feature.verify.last_log`
for the most recent verify run.

- Is there a regression test in the repository's suite? Name it. Would it
  fail if the fix were reverted? Check by reading it against the fix, and
  run it against the base if you need to be sure (in a scratch checkout,
  never in the clone).
- Does it test the root cause, not only the exact input from the issue?
- Are the edge cases in the test plan covered?
- Is it deterministic? Look for time, ordering, network, and shared state.
- Does it fit the repo's test style and layers?

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.intake.path`, `feature.repro.notes_path`,
`feature.repro.path`, `feature.fix.classification`, `feature.conventions`
and the rest. This run fixes a bug. `A` is the attempt number the lead gave
you below.

Write your review to `<feature.run_dir>/code-review/attempt-<A>/tests.md`. Create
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
