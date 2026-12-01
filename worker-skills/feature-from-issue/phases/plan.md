# Phase: plan

Read `feature.intake.path`, `feature.work_dir`, `feature.conventions`, and
`feature.run_dir` from `run.json`. Read the intake, every conventions file,
and the code the change will touch, in the clone (`feature.work_dir`). Do
not edit source files in this phase.

If `<run_dir>/plan.md` already exists, an earlier attempt wrote it. Improve
it rather than starting over.

## Write `<run_dir>/plan.md`

Use these sections, in this order:

- `## Problem`: the user need, in one paragraph.
- `## Acceptance criteria`: copied from the intake and numbered (AC1, AC2,
  and so on). Refine wording only.
- `## Approach`: the design in prose, and why it fits this codebase.
- `## Changes`: files and modules, new or changed interfaces and APIs,
  data and migrations, config, and docs.
- `## Alternatives considered`: at least one, and why it lost.
- `## Test plan`: for each AC, the test that proves it, plus edge and
  failure cases.
- `## Security considerations`: inputs and trust boundaries,
  authentication and authorization, secrets, injection, data exposure,
  and new dependencies. Write `None identified` only after you have
  checked each of these.
- `## Risks and rollback`
- `## Out of scope`

## Design principles the plan must follow

- Make the smallest change that satisfies every AC. Avoid speculative
  abstractions and unrelated refactors.
- Match the patterns, layering, naming, and error handling the codebase
  already uses. Where the conventions files say something, they win.
- Keep public behavior and APIs backward compatible unless the issue asks
  otherwise. Call out any break explicitly.
- Prefer clear, testable seams over clever code.

## Record and end

`rs set feature.plan_path=<run_dir>/plan.md feature.step.plan=pass`
