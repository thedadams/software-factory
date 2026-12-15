# Phase: respond

The last phase of a review run: the code reviewers approved your changes.
Push them and answer the person.

```sh
rs() { bash "<this skill's directory>/run-state" "$@"; }
FB=$HOME/feature-run/pr-review/$(rs get feature.review.run)
cd "$(rs get feature.work_dir)"
```

## 1. Push

Push `<feature.branch>` to the `push` remote, as a plain push: the branch
only gained commits, so it needs no force.

- jj: `jj git push --remote push --bookmark <feature.branch>`
- git: `git push push <feature.branch>`

If the push is refused because someone pushed to the branch meanwhile,
record `feature.stop_reason=respond: the branch moved during the review
run` and `feature.step.respond=fail`, and end your turn.

## 2. Answer

Post the answers from `$FB/response.md`, updated with what the code review
changed. End every body you post with the line
`<!-- software-factory -->`: the lead ignores comments with that marker,
so your own answers never start another review run.

- Each inline review comment (`review-comment <id>` in `ids.txt`): reply
  in its thread,
  `gh api repos/<feature.repo>/pulls/<number>/comments/<id>/replies -f body=@<file>`.
  If that is refused, put the answer in the PR comment below instead.
- Everything else (review bodies, PR comments): one PR comment,
  `gh pr comment <feature.pr_url> --body-file <file>`, answering each in
  turn.

Answer each item once: if this phase runs again, check the PR for answers
you already posted.

## 3. Record and end

```sh
rs set feature.step.respond=pass
```
