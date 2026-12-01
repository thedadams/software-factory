# Code review: design and maintainability

Review the branch's changes against the base. With `feature.vcs`:

- jj: `jj -R <feature.work_dir> diff --git --from '<feature.base_branch>@origin' --to @`
  and `jj -R <feature.work_dir> log -r '<feature.base_branch>@origin..@'`
- git: `git -C <feature.work_dir> diff origin/<feature.base_branch>...HEAD`
  and `git log` for the same range

Read surrounding code as needed.

Judge the implementation's design against the codebase and the files in
`feature.conventions`:

- Consistency: does it follow the existing patterns, naming, layering,
  formatting, and error-handling style?
- Simplicity: no needless abstraction, indirection, or configurability, and
  no dead code, commented-out code, or stray TODOs.
- Cohesion and coupling: each function or type does one thing, and the
  dependencies point the same way as elsewhere in the repo.
- Duplication: does it re-implement something the codebase already has?
- Readability: clear names, small functions, and comments that explain why
  rather than what.
- Public surface: docs, changelog, and help text are updated where the repo
  expects them.
- Commit history: every commit should be atomic and bisectable. Read the
  log, and each commit's own diff (jj: `jj diff --git -r <commit>`; git:
  `git show <commit>`). Flag as `[major]`:
  - a commit that mixes unrelated changes;
  - a commit that cannot build on its own, such as one that uses code
    added by a later commit, or one whose tests arrive in a later commit;
  - a fixup commit ("fix previous commit", "wip", "address review") that
    belongs folded into an earlier one.

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.conventions` and the rest. `A` is the
attempt number the lead gave you below.

Write your review to `<feature.run_dir>/code-review/attempt-<A>/design.md`. Create
the directory if needed. Never edit source files, the plan, `run.json`, or
another reviewer's file.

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
