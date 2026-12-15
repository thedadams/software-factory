# Phase: address

A review run. The factory built this issue earlier and opened a pull
request, and a person has reviewed it. This run addresses their review:
address (this phase), then a code review of your changes, then respond,
which pushes and answers them. The lead recorded the PR as
`feature.pr_url`, and the run's id as `feature.review.run`.

```sh
rs() { bash "<this skill's directory>/run-state" "$@"; }
RUN_DIR=$HOME/feature-run
FB=$RUN_DIR/pr-review/$(rs get feature.review.run)
WORK=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json)
cd "$WORK"
gh auth setup-git
```

## 1. The review

The lead put the person's new reviews and comments in `$FB/feedback.md`,
and the ids of the items to answer in `$FB/ids.txt`. Only what an
allowlisted person wrote reaches you. Read the PR too, for the
conversation so far:

```sh
gh pr view <feature.pr_url> --comments --json state,baseRefName,headRefName,headRepositoryOwner,headRepository,body
```

If it is not `OPEN`, record `feature.stop_reason=address: the pull request
is no longer open` and `feature.step.address=fail`, and end your turn.

## 2. The clone

`BASE` is `baseRefName`, `BRANCH` is `headRefName`, and `PUSH_REPO` is
`<headRepositoryOwner.login>/<headRepository.name>`.

If `run.json` already has `feature.work_dir`, this is the box that built
the PR: keep its `feature.vcs` and verify command. Otherwise, set the clone
up as the resolve phase's section 2 says. Either way, fetch `BASE` from
`origin` and `BRANCH` from `push`, and put the clone on `BRANCH` exactly as
it is on `push`, so a commit someone pushed meanwhile is kept:

- jj: `jj new BRANCH@push`, then `jj bookmark set BRANCH -r @-`
- git: `git checkout -B BRANCH push/BRANCH`

If `run.json` has no `feature.plan_path` (a new box), write
`$RUN_DIR/plan.md` from the issue's acceptance criteria and the PR's
description, for the code reviewers, and record it as `feature.plan_path`.

## 3. Address each item

- Make each change the person asks for, following the implement phase's
  rules: the repo's conventions, a test for each behavior you change, and
  atomic commits that each pass the verify command.
- The branch is pushed and reviewed, so never rewrite its commits: each
  change is a new commit on top.
- Where they ask a question, answer it, and change the code if the answer
  calls for it.
- Where you think a request is a mistake (it breaks something, or
  contradicts the issue or the approved ADR), do not quietly ignore it or
  quietly follow it: say why in your answer, propose an alternative, and
  leave the code as it is on that point so they can decide.
- Never push in this phase. Run the verify command until it passes on
  each new commit and at the tip. The clone must be clean and fully
  committed when you finish.

## 4. Answer

Write `$FB/response.md`: one section per line of `ids.txt`, headed with
that item's kind and id (for example `## review-comment 1234`), with your
answer and the commit that holds the change, by subject. The check refuses
a response that leaves an id unanswered. Write it for the person: direct
and short. The respond phase posts the answers.

## 5. Record and end

```sh
rs set "feature.run_dir=$RUN_DIR" feature.vcs=<VCS> feature.base_branch=<BASE> \
  feature.branch=<BRANCH> feature.push_repo=<PUSH_REPO> "feature.work_dir=$WORK" \
  "feature.verify_command=<command>" feature.step.address=pass
```
