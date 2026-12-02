# Plan review: architecture and design principles

Review `feature.plan_path` against the codebase in `feature.work_dir` and
the files in `feature.conventions`. Judge only design:

- Does the approach fit the existing architecture, layering, and patterns?
  Would a maintainer of this repo design it this way?
- Are the new or changed interfaces minimal, cohesive, and consistent with
  the existing APIs? Is each responsibility in the right module?
- Is it the smallest design that satisfies every AC? Flag scope creep,
  speculative abstraction, and unrelated refactors.
- Is backward compatibility preserved, or is every break called out?
- Is something simpler available that was not considered?

## The ADR and the person's review

If `feature.adr_path` is set, review the ADR with the plan: the two must
agree, and the ADR must state the decision clearly enough for a person to
approve it. If `<feature.run_dir>/adr-review/` holds earlier rounds, a
person has already reviewed the ADR: read their feedback and the
worker's responses. The decisions they asked for are settled. Do not flag
them as findings unless one is unsafe or wrong (a security hole, broken
behavior); then say so as a blocker, so the person sees it.

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.conventions` and the rest. `A` is the
attempt number the lead gave you below.

Write your review to `<feature.run_dir>/design-review/attempt-<A>/architecture.md`. Create
the directory if needed. Never edit source files, the plan, `run.json`, or
another reviewer's file.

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
