# Phase: workspace

Put the clone on the run's branch and settle the verify command. This box
holds only this run, so the clone is the workspace: there is no separate
worktree or jj workspace to create.

```sh
rs() { bash "<this skill's directory>/run-state" "$@"; }
RUN_DIR=$HOME/feature-run
WORK=$(jq -r '.sources[] | select(.slug == "primary") | .target' /etc/discobox/sandbox.json)
cd "$WORK"
```

`VCS` is `feature.vcs` (`jj` or `git`). Use only that tool for version
control below. Let git reach GitHub with the box's token, once:
`gh auth setup-git`.

## 1. Base branch

Use `$FEATURE_BASE_BRANCH` if it is set. Otherwise ask GitHub for the
default branch, and never use local `HEAD`:

```sh
BASE=$(gh repo view <feature.repo> --json defaultBranchRef -q .defaultBranchRef.name)
```

Then fetch it:

- jj: `jj git fetch --remote origin --branch "$BASE"`
- git: `git fetch --prune origin "$BASE"`

If `BASE` is empty or the fetch fails, set
`feature.stop_reason=workspace: cannot resolve base branch` and
`feature.step.workspace=fail`, and end your turn.

Then set up the `push` remote, where this run's branch goes. `PUSH_REPO`
is `$FEATURE_PUSH_REPO` if it is set, otherwise `<feature.repo>`. When it
differs from `<feature.repo>` it is a fork: the branch goes there, the PR
is opened on `<feature.repo>`, and the box's token can push nowhere else.
Do not push to `origin` then, even if the repository's docs ask for a
fork by another name: `PUSH_REPO` is that fork.

- jj: `jj git remote add push https://github.com/$PUSH_REPO.git`, or
  `jj git remote set-url push ...` if it already exists.
- git: `git remote add push https://github.com/$PUSH_REPO.git`, or
  `git remote set-url push ...` if it already exists.

## 2. Branch

- `BRANCH`: reuse `feature.branch` if it is set. Otherwise use
  `feature/<number>-<slug>`, where `<slug>` is the issue title in lowercase,
  with `[a-z0-9-]` only and at most 40 characters. In jj this is a bookmark
  name.
- Fetch `BRANCH` from `push`, in case an earlier run pushed it
  (`jj git fetch --remote push --branch BRANCH`, or
  `git fetch push BRANCH`). A branch the remote does not have is not an
  error here.
- Start the work where it should begin:
  - jj: `jj new <START>`, where `<START>` is `BRANCH` when that bookmark
    exists, `BRANCH@push` when only the remote has it, otherwise
    `BASE@origin`. Do not create the bookmark here; the implementer sets it
    on its first commit.
  - git: if `BRANCH` exists locally, `git checkout BRANCH`; if only
    `push` has it, `git checkout -b BRANCH push/BRANCH`; otherwise
    `git checkout -b BRANCH origin/BASE`.

## 3. Verify command

The verify command must build, lint, and test the project in one shell
command run from `WORK`. Pick it like this:

1. If `$FEATURE_VERIFY_COMMAND` is non-empty, use it exactly.
2. Otherwise derive it from what the project already runs, in this order:
   CI workflows (`.github/workflows/*.yml`), `AGENTS.md`, `CLAUDE.md`,
   `CONTRIBUTING.md`, then a `Makefile`, `justfile`, or `Taskfile`, then
   the language's tooling (`package.json` scripts, `go.mod`, `Cargo.toml`,
   `pyproject.toml`). Prefer an existing aggregate target such as
   `make check` over stitching commands together.

Install what it needs in this box first (apt, brew, mise, nix: whatever the
repository's own setup says). The check runs it in a login shell
(`bash -lc`), so a tool must be on PATH there, not only in your shell.

Run it once in `WORK` before any change. This is the baseline, and its log
goes to `$RUN_DIR/verify-baseline.log`. If the baseline fails, the base
branch is already broken and nothing can be verified on top of it. Set
`feature.stop_reason=workspace: baseline verify fails on <BASE>: <first error>`
and `feature.step.workspace=fail`, and end your turn.

## 4. Conventions

List the files that define how this repository wants code written, if they
exist: `AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `docs/adr/`, style or
lint configs, and PR templates.

## 5. Record and end

```sh
rs set feature.base_branch=<BASE> feature.branch=<BRANCH> feature.push_repo=<PUSH_REPO> \
  feature.work_dir=<absolute WORK> "feature.verify_command=<command>" \
  "feature.conventions=<comma-separated paths, or none>" \
  feature.step.workspace=pass
```
