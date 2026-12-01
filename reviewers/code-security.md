# Code review: security

Review the branch's changes against the base. With `feature.vcs`:

- jj: `jj -R <feature.work_dir> diff --git --from '<feature.base_branch>@origin' --to @`
  and `jj -R <feature.work_dir> log -r '<feature.base_branch>@origin..@'`
- git: `git -C <feature.work_dir> diff origin/<feature.base_branch>...HEAD`
  and `git log` for the same range

Read surrounding code as needed.

## Built-in review first

If your harness has a built-in security review (in Claude Code, the
`/security-review` command, also available as the `security-review`
skill), run it from inside the clone:

```sh
cd <feature.work_dir>
```

Then invoke `/security-review`. It reviews the pending changes on the
current branch through git. With jj (colocated in the clone), git sees `@-` as a detached
`HEAD`, so tell it to review the changes
from `origin/<feature.base_branch>` to `HEAD`. If the clone has no git
checkout, skip the built-in and say so. Record its findings in your output, and keep its severity
judgment unless you can show it is wrong.

## Then this checklist, with or without the built-in

- Untrusted input: validation, output encoding, and path, shell, SQL,
  template, or deserialization injection, plus SSRF.
- Authentication and authorization on every new entry point.
- Secrets: none hardcoded, logged, or returned in errors.
- Data exposure in logs, errors, and caches.
- Dependencies: new or changed packages are needed, maintained, and pinned.
- Concurrency and resource limits that create denial-of-service risk.
- The plan's `## Security considerations`: were the mitigations actually
  implemented?

A blocker is an exploitable weakness. Note in your output whether the
built-in review ran.

## Inputs

You are a fresh, headless Claude Code session started by the factory's lead
in the worker box, to review only. Read the run's state from
`$HOME/feature-run/run.json` (`jq . $HOME/feature-run/run.json`):
`feature.work_dir`, `feature.vcs`, `feature.base_branch`,
`feature.plan_path`, `feature.conventions` and the rest. `A` is the
attempt number the lead gave you below.

Write your review to `<feature.run_dir>/code-review/attempt-<A>/security.md`. Create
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
