# Plan review: root cause and the size of the fix

Review `feature.plan_path` against the intake, the reproduction
(`feature.repro.notes_path` and its script), and the code in
`feature.work_dir`. Judge whether the plan fixes the right thing at the
right size:

- **Root cause.** Is `## Root cause` the first thing that goes wrong, or
  only where the error surfaces? Read the code it names. Does it explain
  every symptom in the reproduction? A plan that treats a symptom is a
  blocker.
- **Classification.** The rule is the simplest fix possible, touching as
  few lines and files as needed, unless the bug comes from a design flaw
  or an architectural problem, in which case fixing the flaw comes first.
  - For `minimal`: is the fix as small as it can be? Flag every file, line,
    refactor, rename, or cleanup the bug does not need. Is there in fact a
    design flaw here that a minimal fix would only paper over, so the same
    bug would come back? Say so, with evidence.
  - For `design_flaw`: is the flaw real and named, and does the plan show
    why a minimal fix would not hold? Does the fix correct the flaw
    everywhere it shows, and stop there? Flag scope beyond the flaw.
- **Fit.** Does the fix follow the codebase's existing patterns, layering,
  and conventions? Is public behavior kept, apart from the bug, and is
  every other change called out?
- Is there a simpler fix that was not considered?

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.intake.path`, `feature.repro.notes_path`,
`feature.repro.path`, `feature.fix.classification`, `feature.conventions`
and the rest. This run fixes a bug. `A` is the attempt number the lead gave
you below.

Write your review to `<feature.run_dir>/design-review/attempt-<A>/rootcause.md`. Create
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
