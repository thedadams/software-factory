# Phase: resolve

A conflict run. The factory built this issue in an earlier run and opened
a pull request, which now conflicts with its base branch. This run has no
other phases: rebase the PR's branch onto its base branch, resolve the
conflicts, verify, and push it back. The lead recorded the PR as
`feature.pr_url`.

```sh
rs() { bash "<this skill's directory>/run-state" "$@"; }
RUN_DIR=$HOME/feature-run
WORK=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json)
cd "$WORK"
gh auth setup-git
```

## 1. The pull request

```sh
gh pr view <feature.pr_url> --json state,mergeable,baseRefName,headRefName,headRepositoryOwner,headRepository
```

- If it is not `OPEN`, there is nothing to do: record
  `feature.stop_reason=resolve: the pull request is no longer open` and
  `feature.step.resolve=fail`, and end your turn.
- `BASE` is `baseRefName`, `BRANCH` is `headRefName`, and `PUSH_REPO` is
  `<headRepositoryOwner.login>/<headRepository.name>`.

## 2. The clone

Choose `VCS` from `$FEATURE_VCS` as the intake phase says (for jj, run
`jj git init --colocate` in `$WORK` first; the check reads the clone with
git). Then set the `push` remote to `https://github.com/$PUSH_REPO.git`
and fetch `BASE` from `origin` and `BRANCH` from `push`, as the workspace
phase does, and put the clone on `BRANCH` as it is on `push`:

- jj: `jj new BRANCH@push`, then `jj bookmark set BRANCH -r @-` if
  the bookmark does not track it yet
- git: `git checkout -B BRANCH push/BRANCH`

Settle the verify command as the workspace phase's section 3 says. Read
`AGENTS.md`, `CLAUDE.md` and `CONTRIBUTING.md` if they exist.

## 3. Rebase onto the base

Note the branch's tip on `push` now (`OLD`): the push below replaces
exactly that, and nothing newer.

- jj: `jj rebase -b BRANCH -d BASE@origin`. Resolve each conflicted commit
  that `jj log -r 'conflicts()'` lists, oldest first: `jj new <commit>`,
  fix the files, `jj squash`. Then `jj new BRANCH` so `@` is empty on top.
- git: `git rebase origin/BASE`. At each stop, fix the files, `git add`
  them, and `git rebase --continue`.

Resolve each conflict in the commit where it arises, so every commit
still builds on its own, and keep the commits as they were otherwise: no
merge commits, no squashing them together. Keep what both sides meant:
what the base branch changed, and what this PR adds on top. Read the base
branch's commits that touch the conflicted files
(`git log origin/BASE -- <file>`) to understand them. Do not drop either
side's behavior to make it apply.

If a conflict needs a decision about what the product should do, because
both sides changed the same behavior in incompatible ways, do not guess.
Record `feature.needs_human=<the question, with both sides>` and
`feature.stop_reason=resolve: needs a person`, comment the question on the
PR (ending with the line `<!-- software-factory -->`), record
`feature.step.resolve=fail`, and end your turn.

## 4. Verify and push

Run the verify command at the tip until it passes, fixing what the rebase
broke in the commit that breaks it. Then push the rewritten branch. This
is the one phase allowed to replace a pushed branch, and only with a
lease on `OLD`, so a commit someone else pushed meanwhile is never lost:

- jj: `jj git push --remote push --bookmark BRANCH` (jj refuses it if the
  remote moved since the fetch)
- git: `git push --force-with-lease=BRANCH:<OLD> push BRANCH`

Never a plain `--force`. If the push is refused because the branch moved
on `push`, fetch it and start this phase over from section 2.

## 5. Tell the reviewers, record, end

Comment on the PR: that the branch was rebased onto `BASE` (its commit
ids changed), which files conflicted, how you resolved each, and that the
verify command passed. End the comment with the line
`<!-- software-factory -->`, so the lead does not take it for a review.
Then:

```sh
rs set "feature.run_dir=$RUN_DIR" feature.vcs=<VCS> feature.base_branch=<BASE> \
  feature.branch=<BRANCH> feature.push_repo=<PUSH_REPO> "feature.work_dir=$WORK" \
  "feature.verify_command=<command>" feature.step.resolve=pass
```

The lead's check confirms that the pushed branch holds `BASE`'s current
tip, with no merge commits on top of it, and that the verify command
passes there.
