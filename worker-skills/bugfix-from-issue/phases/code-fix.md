# Phase: code-fix

The lead has just run four independent code reviewers, each a fresh
headless Claude session in this box. `A` is the attempt number in the
lead's message. Read their reviews in
`<feature.run_dir>/code-review/attempt-<A>/`: `correctness.md`,
`scope.md`, `tests.md`, and `security.md`.

- If no review has an open `[blocker]` or `[major]` finding, change nothing,
  record `feature.step.code-fix=pass`, and end your turn.
- Otherwise `cd <feature.work_dir>` and fix every blocker and major finding,
  following the same rules as the fix phase:
  - the repo's conventions
  - the rule of the fix: as few lines and files as the fix needs (see
    `feature.fix.classification`), so fix each finding without growing
    the change beyond it
  - a test for each behavior you change, and the regression test still
    fails without the fix
  - never edit the frozen reproduction in `<feature.run_dir>/repro/`
  - atomic, bisectable commits: every commit builds and passes
    `feature.verify_command` on its own
  - fold each fix into the commit that introduced the problem, instead of
    adding a "fix review findings" commit on top (jj: make the fix in a new
    change, then `jj squash --into <change>`, or `jj absorb`; git: `git
    commit --fixup <commit>`, then `GIT_SEQUENCE_EDITOR=: git rebase -i
    --autosquash origin/<feature.base_branch>`). A fix that is a new,
    self-contained change of its own gets its own commit.
  - only rewrite commits that are not on `origin` yet; a fix for a commit
    that is already pushed goes in a new commit
  - the repo's commit style, or Conventional Commits if it has none
  - jj: `jj bookmark set <feature.branch> -r @-` after each commit, squash,
    or absorb
  - never push
  When reviewers disagree, choose the safer option and say why.
- Run `feature.verify_command` until it passes, on each commit you changed
  as well as the tip (see the fix phase for how), and run the
  reproduction again: it must still exit 0. The clone must be clean and
  fully committed when you finish, as in the fix phase.
- Write `<feature.run_dir>/code-review/attempt-<A>/fixes.md`. Map each
  blocker and major finding to the commit that now holds its fix (by
  subject, since squashing changes commit ids), and list any minor
  findings you deferred, with reasons.
- Record `feature.step.code-fix=pass` and end your turn. The lead's check
  then judges this round's reviews. If they had open blocker or major
  findings, the check fails the round on purpose and the lead starts a new
  one to review your fixes.
