# Code review: correctness of the fix

Review the branch's changes against the base. With `feature.vcs`:

- jj: `jj -R <feature.work_dir> diff --git --from '<feature.base_branch>@origin' --to @`
  and `jj -R <feature.work_dir> log -r '<feature.base_branch>@origin..@'`
- git: `git -C <feature.work_dir> diff origin/<feature.base_branch>...HEAD`
  and `git log` for the same range

Read surrounding code as needed.

Check the change against the plan's `## Root cause` and `## Fix`, and the
intake's acceptance criteria:

- Does the change correct the root cause the plan names, or only mask the
  symptom? Would the bug come back through another path?
- Is every acceptance criterion met? List each with `met` or `not met` and
  the evidence.
- Did the fix break anything that relied on the old behavior? Look at the
  callers.
- Bugs the fix itself adds: logic errors, off-by-one errors, nil or empty
  handling, races, and resource leaks.
- Error handling: are errors surfaced the way the codebase does it, and
  never swallowed?
- Read the reproduction script (`feature.repro.path`) and the last
  reproduction log (`feature.repro.last_log`): does it pass because the
  bug is fixed, rather than because of something incidental?
- Does the change match the approved plan? Call out deviations, and say
  whether they are justified.

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.intake.path`, `feature.repro.notes_path`,
`feature.repro.path`, `feature.fix.classification`, `feature.conventions`
and the rest. This run fixes a bug. `A` is the attempt number the lead gave
you below.

Write your review to `<feature.run_dir>/code-review/attempt-<A>/correctness.md`. Create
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
