# Phase: publish

Read `run.json`, then `cd <feature.work_dir>`. PR mode is `feature.pr_mode`
(`draft` or `ready`; the lead skips this phase for `none`). Never merge.

This phase may run more than once, so every action must be safe to repeat.

1. Push without force, using `feature.vcs`:
   - jj: `jj git push --remote push --bookmark <feature.branch>`
   - git: `git push -u push <feature.branch>`

   If the push is rejected because the remote branch has diverged, do not
   force, and do not pass any flag that overrides the check. Set
   `feature.stop_reason=publish: remote branch diverged` and
   `feature.step.publish=fail`, and end your turn.
2. Write `<feature.run_dir>/pr-body.md`. Use the repo's PR template
   (`.github/pull_request_template.md`) if it has one. Otherwise include:
   - a summary of the bug and its root cause
   - the fix's classification (`feature.fix.classification`): for
     `minimal`, one line; for `design_flaw`, the flaw and why a smaller
     fix would not hold
   - how to reproduce it (from `feature.repro.notes_path`), and that the
     reproduction now passes
   - the regression test, and that it fails without the fix
   - an acceptance-criteria checklist with test evidence
   - the verify command and result
   - a review summary: plan review rounds, code review rounds, the
     security review outcome, including whether the built-in security
     review ran
   - the line `Closes #<feature.issue_number>`
3. Look for an open PR for this branch. Pass `--repo <feature.repo>` to
   every `gh` command. `<HEAD>` is `<feature.branch>`, or
   `<fork owner>:<feature.branch>` when `feature.push_repo` is a fork
   (differs from `feature.repo`):
   `gh pr list --repo <feature.repo> --head <feature.branch> --state open --json url,isDraft`.
   - If there is none, run `gh pr create --repo <feature.repo>
     --base <feature.base_branch> --head <HEAD> --title "<title>"
     --body-file <pr-body.md>`, and add `--draft` when the PR mode is
     `draft`. Use the repo's title style; if it has none, use a
     Conventional Commits `fix:` title.
   - If there is one, run `gh pr edit <url> --body-file <pr-body.md>`.
     If the PR mode is `ready` and the PR is a draft, run `gh pr ready <url>`.
4. Record `feature.pr_url=<url>` and `feature.step.publish=pass`, and end
   your turn. Say in your last message whether the PR is a draft or ready.
