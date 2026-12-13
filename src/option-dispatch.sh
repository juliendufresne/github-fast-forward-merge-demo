
# ================================================================ Option 3 (src/option-dispatch.sh)

OPTION_TITLE='option 3, the Actions "Run workflow" button'
OPTION_SHORT='merged by running the Fast-forward workflow from Actions, with the version of the release'
SCRIPT_NAME=ff-dispatch.sh
DEFAULT_REPO_NAME=ff-demo-dispatch
OPTION_SCENARIOS='s01 s02 s03 s04 s05 s06 s07 s08 s09 s10 s15 s16'

option_trigger() {
    printf '%s' 'Go to **Actions > Fast-forward > Run workflow**, keep *Use workflow from* on `@DEFAULT@`, enter `@VERSION@` (or `@BRANCH@`), and click **Run workflow**.'
}

option_where_ok() {
    printf '%s' 'The run is green, and comments on this pull request with what it did.'
}

option_where_refused() {
    printf '%s' 'The run fails (red): its summary and its annotation give every reason, and it comments on this pull request with them; the `Fast-forward` check shows them too.'
}

option_retry() {
    printf '%s' 'run the workflow again'
}

option_s08_step() {
    printf '%s' 'Notice that the workflow cannot be asked for this branch: it only takes a release version.'
}

option_s08_result() {
    printf '%s' 'Nothing can merge it: the Fast-forward workflow only takes a `release/X.Y.Z`.'
}

option_s09_result() {
    printf '%s' 'The Fast-forward workflow is not involved: it only merges `release/*` into `@DEFAULT@`.'
}

option_make_stale() { :; }
option_ensure_stale() { :; }

option_text() {
    case $1 in
        s15) cat <<'EOF'
### What this covers

The input of the workflow is free text (a `workflow_dispatch` input cannot list the branches):
the workflow refuses what does not name an open release, and a run from another branch.

### What to do

Go to **Actions > Fast-forward > Run workflow**, and run it:

1. with `9.9.9` (no such release);
1. with `latest` (not a version);
1. with *Use workflow from* set to any `release/*` branch, and its version.

### Expected result

1. The run fails: "There is no branch `release/9.9.9`."
1. The run fails: "`latest` is not a release: enter `X.Y.Z` or `release/X.Y.Z`."
1. The run fails: "Run this workflow from `@DEFAULT@`, not from `release/...`" (only `@DEFAULT@` can use the App key).

This issue is never used up: it stays open.
EOF
        ;;
        s16) cat <<'EOF'
### What this covers

The branch `@BRANCH@` exists, but nobody opened its pull request: the workflow needs it, because
the approvals and the conversations are checked on the pull request (and GitHub marks it as
merged).

### What to do

Go to **Actions > Fast-forward > Run workflow**, keep *Use workflow from* on `@DEFAULT@`, enter
`@VERSION@`, and click **Run workflow**.

### Expected result

- The run fails: "There is no open pull request `@BRANCH@` -> `@DEFAULT@`: open one first".
- Once a release is merged (S01), running the workflow again with its version fails too: "already merged".
- If you open the pull request of `@BRANCH@`, `./@SCRIPT@ scenarios` closes this issue and creates a new S16 with another release branch.
EOF
        ;;
    esac
}

option_readme_how() {
    cat <<'EOF'
Open the pull request `release/X.Y.Z` -> `__DEFAULT_BRANCH__` as usual (the approvals and the
conversations are checked on it). To merge it, go to **Actions > Fast-forward > Run workflow**,
keep *Use workflow from* on `__DEFAULT_BRANCH__`, enter the release (`X.Y.Z` or `release/X.Y.Z`),
and click **Run workflow**.

The *Fast-forward* workflow (`workflow_dispatch`) checks everything, moves `__DEFAULT_BRANCH__` to
the head of the release, and comments on the pull request. A refusal fails the run (red), with
every reason in its summary and in a comment. The release is typed, not clicked: it is hard to
merge the wrong one by accident, but it happens away from the pull request.
EOF
}

option_readme_manual() {
    cat <<'EOF'
- **Changes requested**: a second person with write access requests changes on S01, then you run
  the workflow: refused, "1 reviewer(s) requested changes".
- **Person without the right to merge**: only people with write access can run a workflow. Alone,
  set the variable `FF_MERGERS` to another login (Settings > Secrets and variables > Actions >
  Variables), then run it: refused, "not listed in FF_MERGERS". Delete the variable afterwards.
- **Fork**: a pull request from a fork to `__DEFAULT_BRANCH__` gets a failing `Fast-forward`
  check; its branch is not in this repository, so the workflow does not find it.
EOF
}
