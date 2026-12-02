# Plan review: regression test and risk

Review `feature.plan_path`'s `## Test plan` and `## Risks and rollback`
against the root cause, the reproduction, and the repo's existing tests in
`feature.work_dir`:

- Is there a regression test in the repository's own suite (not just the
  reproduction script) that would fail on the base and pass with the fix?
  Does it test the root cause, not just the one input from the issue?
- Are edge cases the root cause suggests covered, and only those? A bug fix
  does not need a test suite for unrelated behavior.
- Does the test fit the repo's existing test style and layers? Are mocks
  used only at real boundaries? Is it deterministic?
- What else depends on the behavior being changed? Are those callers named,
  with a rollback?

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.intake.path`, `feature.repro.notes_path`,
`feature.repro.path`, `feature.fix.classification`, `feature.conventions`
and the rest. This run fixes a bug. `A` is the attempt number the lead gave
you below.

Write your review to `<feature.run_dir>/design-review/attempt-<A>/testing.md`. Create
the directory if needed. Never edit source files, the plan, the
reproduction, `run.json`, or another reviewer's file.

## Output

Use these sections:

- `## Verdict`: exactly `approve` or `iterate`.
- `## Findings`: one bullet per finding, tagged `[blocker]`, `[major]`,
  or `[minor]`, with a file:line or plan section and a concrete reason.
- `## Required changes`: what must change for `approve`. Write `None` when
  approving.

Use `iterate` only when there is at least one blocker or major finding.
Minor findings never block approval.

The verdict is your output. The lead's check reads your file and judges it
independently, so make the findings speak for themselves. When the file is
written, stop.
