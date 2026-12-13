# __REPO__: __OPTION_TITLE__

Demo of merging release branches into `__DEFAULT_BRANCH__` **by fast-forward**: the history of
`__DEFAULT_BRANCH__` stays linear, and the commits of a release reach it unchanged (same SHAs,
same signatures, and the tag is the commit tested on staging). GitHub's merge buttons cannot do
this (merge, squash and rebase all create or rewrite commits), so they stay greyed out on
`__DEFAULT_BRANCH__`, and a GitHub App moves the branch instead. GitHub then marks the pull request
as **Merged** by itself, because its head is now in `__DEFAULT_BRANCH__`.

This repository was created by [`__SCRIPT__`](__SCRIPT__), its first commit.

## How to merge a release

__OPTION_HOW__

## How it works

- Ruleset `default-branch-fast-forward-only`: "Restrict updates" on `__DEFAULT_BRANCH__`, with the
  App as the only bypass actor, and the pull request rules (approvals, conversations). GitHub
  still shows "Ready to merge" when they are met, but the merge buttons stay greyed out.
- Ruleset `default-branch-protect`: no deletion, no force push of `__DEFAULT_BRANCH__`.
- Ruleset `release-branches`: pull requests required on `release/*` (admins and the App bypass it).
- `.github/workflows/fast-forward-check.yaml`: the `Fast-forward` check run of every pull request
  to `__DEFAULT_BRANCH__`: grey (how to merge) for `release/*`, red for anything else.
- `.github/workflows/fast-forward.yaml` and `.github/scripts/ff-lib.sh`: the checks (permission,
  draft, approvals, change requests, conversations, CI, `__DEFAULT_BRANCH__` ancestor of the
  release), then the move of `__DEFAULT_BRANCH__` (`PATCH git/refs` with `force=false`: GitHub
  refuses anything but a fast-forward). A refusal lists every reason at once.
- `.github/workflows/workflow-tag-release.yaml`: tags and releases `X.Y.Z`, and closes the
  milestone `X.Y.Z`, when the pull request `release/X.Y.Z` is merged.
- Variables: `FF_APP_ID`, `FF_APP_CLIENT_ID`, `FF_REQUIRED_APPROVALS`
  (`./__SCRIPT__ set-approvals N`), and optionally `FF_MERGERS` (comma-separated logins allowed
  to merge). Environment `fast-forward`: the App key, usable from `__DEFAULT_BRANCH__` only.

## Demo scenarios

Every scenario is an open pull request (or an issue) labelled `demo-scenario`. Its description
says what it covers, what to do and what should happen.

__SCENARIOS__

- `./__SCRIPT__ status`: which scenarios are ok, missing or used.
- `./__SCRIPT__ scenarios`: recreates the missing or used ones, and rebases the ones that must be
  up to date with `__DEFAULT_BRANCH__` (it runs the *Demo scenarios* workflow and waits for it).
- The *Demo scenarios* workflow (`.github/workflows/demo-scenarios.yaml`) also runs by itself
  when a demo pull request is merged or closed. **It is demo tooling, not part of the release
  flow**: a real repository only needs the other workflows.

### Scenarios that need a second person, or a setting

__MANUAL__
