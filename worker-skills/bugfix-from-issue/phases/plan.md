# Phase: plan

Find the bug's root cause and plan the fix. Read `feature.intake.path`,
`feature.repro.notes_path`, `feature.work_dir`, `feature.conventions`, and
`feature.run_dir` from `run.json`. Read the intake, the reproduction, every
conventions file, and the code involved, in the clone
(`feature.work_dir`). Do not edit source files in this phase. You may run
the reproduction, add temporary logging outside the clone, or use a
debugger, as long as the clone is unchanged when you finish.

If `<run_dir>/plan.md` already exists, an earlier attempt wrote it. Improve
it rather than starting over.

## 1. Find the root cause

Trace the bug from the symptom back to the first thing that goes wrong:
the line, condition, or assumption that is incorrect. Do not stop at the
place where the error surfaces. Confirm it: you should be able to say why
the reproduction fails, and why the fix you have in mind makes it pass.

Look at the history of that code (`git log -L`, `jj log` on the file, or
`git blame`) for the change that introduced the bug and for its intent.

## 2. Classify the fix

Choose exactly one:

- `minimal`: the cause is a local mistake (a wrong condition, a missing
  case, a bad default, a misused API). The fix is the smallest change
  that corrects it: as few lines and files as possible, and nothing else.
  This is the default.
- `design_flaw`: the cause is the design itself, so any small fix would
  only paper over it, and the same class of bug would return elsewhere or
  later (for example, state that two components each own, an invariant
  nothing enforces, a layering that forces every caller to remember the
  same check). Fixing the flaw is then the point. The change may be as
  large as the flaw requires, and no larger.

Choose `design_flaw` only with evidence: name the flaw, show why the
`minimal` fix would not hold, and list the other places the same bug
exists or could. When in doubt, `minimal`.

## 3. Write `<run_dir>/plan.md`

Use these sections, in this order:

- `## Bug`: the expected and actual behavior, in one paragraph.
- `## Root cause`: what goes wrong, where (file:line), and why, with the
  evidence that confirms it. Include the commit that introduced it, if you
  found it.
- `## Classification`: `minimal` or `design_flaw`, and the argument for it.
  For `design_flaw`: the flaw, why a minimal fix would not hold, and every
  other place it shows.
- `## Fix`: exactly what changes, file by file. For `minimal`, it should be
  short enough to read at a glance; justify every file beyond the first.
- `## Alternatives considered`: at least one, and why it lost. For
  `minimal`, include the larger fix you rejected; for `design_flaw`, the
  minimal fix you rejected.
- `## Test plan`: the regression test that fails on the base and passes
  with the fix (where it goes, and what it asserts), plus any edge cases
  the root cause suggests. The reproduction script is not the regression
  test: the test lives in the repository's own suite.
- `## Security considerations`: does the bug or the fix touch input
  handling, authentication or authorization, secrets, injection, or data
  exposure? Write `None identified` only after you have checked each.
  A bug that is itself exploitable should have stopped at intake as
  `security_sensitive`; if it is, say so here and stop the phase for a
  person.
- `## Risks and rollback`: what else depends on the behavior you change.
- `## Out of scope`: the cleanups and related problems you noticed and are
  deliberately leaving alone.

## Record and end

```sh
rs set feature.plan_path=<run_dir>/plan.md feature.fix.classification=<minimal|design_flaw> \
  feature.step.plan=pass
```
