# Phase: adr-publish

Put the ADR in front of a person: commit it, push the branch, and open (or
update) a draft PR. This phase runs after the design reviewers approve the
plan, and again after each revision. Every action must be safe to repeat.

Read `run.json`, then `cd <feature.work_dir>`. Use `feature.vcs`.

## 1. Commit the ADR

Copy `feature.adr_path` to `feature.adr.repo_path` in the clone,
unchanged: the check compares the two byte for byte. Commit only that
file; there is no code on the branch yet.

- The first time: `docs(adr): <title>` (or the repo's commit style).
- After a revision: a new commit, `docs(adr): revise <title>`. The earlier
  ADR commits are pushed, so never rewrite them.
- jj: `jj commit -m "<message>"`, then `jj bookmark set <feature.branch> -r @-`.
- git: `git add <path>` and `git commit` on `feature.branch`.

If nothing changed since the last publish, skip the commit.

## 2. Push

Push without force:

- jj: `jj git push --remote push --bookmark <feature.branch>`
- git: `git push -u push <feature.branch>`

If the push is rejected because the remote branch has diverged, do not
force. Set `feature.stop_reason=adr-publish: remote branch diverged` and
`feature.step.adr-publish=fail`, and end your turn.

## 3. The draft PR

Pass `--repo <feature.repo>` to every `gh` command. `<HEAD>` is
`<feature.branch>`, or `<fork owner>:<feature.branch>` when
`feature.push_repo` is a fork (differs from `feature.repo`). Look for an
open PR for the branch:
`gh pr list --repo <feature.repo> --head <feature.branch> --state open --json url`.

Write `<feature.run_dir>/adr-pr-body.md`:

- that this PR holds an ADR for review, and no code yet: the code follows
  once the ADR is approved, in this same PR;
- a link to the ADR file on the branch;
- a short summary of the plan (approach, test plan, risks), so the person
  sees what will be built against the ADR;
- how to review: comment on the ADR's lines, or on the PR, and submit the
  review; the factory revises the ADR and comes back. To approve, add the
  label `<prefix>:adr-approved` to this PR (the build label's prefix,
  usually `db`), or approve it if GitHub lets you;
- the line `Closes #<feature.issue_number>`.

If there is no PR, create it as a draft: `gh pr create --repo
<feature.repo> --draft --base <feature.base_branch> --head
<HEAD> --title "<title>" --body-file <adr-pr-body.md>`. Use the
repo's PR title style, or a Conventional Commits `feat:` title. Otherwise
update its body: `gh pr edit <url> --body-file <adr-pr-body.md>`.

## 4. Answer the last round

After a revision (`feature.adr.round` is set and
`<feature.run_dir>/adr-review/round-<n>/response.md` exists), post the
answers where the person will see them:

- Each inline review comment (`review-comment <id>` in `ids.txt`): reply
  in its thread,
  `gh api repos/<feature.repo>/pulls/<number>/comments/<id>/replies -f body=@<file>`.
  If that is refused, put the answer in the PR comment below instead.
- Everything else (review bodies, PR comments): one PR comment,
  `gh pr comment <url> --body-file <file>`, answering each in turn and
  saying what changed in the ADR.

Answer each item once: if this phase runs again in the same round, check
the PR for answers you already posted.

## 5. The issue comment

If `feature.issue_comments` is `true`, update the run's sticky issue
comment (see the report phase for how to find and edit it): the ADR is
ready for review, with the PR link and how to approve it.

## 6. Record and end

```sh
rs set feature.pr_url=<url> feature.step.adr-publish=pass
```

The lead then stops this box until the person answers.
