# Phase: plan

This phase writes two documents: the plan, for the implementer and the
reviewers, and, when ADR review is on (`$FEATURE_ADR_REVIEW` is
`always`), an architecture decision record for a person to review and
approve before any code is written.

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

## Write the ADR (when `$FEATURE_ADR_REVIEW` is `always`)

The ADR records the decision the plan makes, for the person who approves
it and for whoever reads the code later. It is the contract: once a person
approves it, the implementation must follow it and cannot change it.

Write it to `<run_dir>/adr.md`, not into the clone. The adr-publish phase
commits it after the design review.

- **Where it will live:** use the repository's ADR directory and its
  numbering, file naming, and template, if it has them (look in
  `feature.conventions`, `docs/adr/`, `docs/decisions/`, `adr/`). Take the
  next free number. If the repository has none, use
  `docs/adr/0001-<slug>.md`. This is `feature.adr.repo_path`, relative to
  the clone's root.
- **What it holds:** use the repository's template if it has one, but it
  must have these sections (add them to a template that lacks them):
  - `# <number>. <title>`, then `Status: Accepted` and the date. The ADR
    merges only with its approved implementation, so the merged file is
    accepted.
  - `## Context`: the problem, the forces, and the constraints, linking
    the issue.
  - `## Decision`: what will be built and how, at the level a reviewer
    must agree to: interfaces, data, behavior, and the boundaries it
    respects. Not a file-by-file change list; that stays in the plan.
  - `## Alternatives`: the options considered, and why each lost.
  - `## Consequences`: what gets easier and harder, risks, and follow-up
    work.
- Keep it short and concrete. Every claim in it must match the plan.

## Record and end

`rs set feature.plan_path=<run_dir>/plan.md feature.step.plan=pass`

With an ADR, also record `feature.adr_path=<run_dir>/adr.md` and
`feature.adr.repo_path=<relative path in the repository>` in the same
call.
