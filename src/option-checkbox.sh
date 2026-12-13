
# ================================================================ Option 2 (src/option-checkbox.sh)

OPTION_TITLE='option 2, the "Fast-forward now" checkbox'
OPTION_SHORT='merged by ticking "Fast-forward now" in a comment of the App on its pull request'
SCRIPT_NAME=ff-checkbox.sh
DEFAULT_REPO_NAME=ff-demo-checkbox
OPTION_SCENARIOS='s01 s02 s03 s04 s05 s06 s07 s08 s09 s10 s11'

option_trigger() {
    printf '%s' 'Tick **Fast-forward now** in the comment of the App (Conversation tab).'
}

option_where_ok() {
    printf '%s' 'The App'"'"'s comment says **Fast-forwarded**, without the checkbox.'
}

option_where_refused() {
    printf '%s' 'The App'"'"'s comment is rewritten: **Fast-forward refused**, with every reason, and the checkbox unticked again when a new tick can succeed without a push (removed otherwise). The `Fast-forward` check shows the reasons too.'
}

option_retry() {
    printf '%s' 'tick the box again'
}

option_s08_step() {
    printf '%s' 'Notice that the App posted no comment, so there is no checkbox to tick.'
}

option_s08_result() {
    printf '%s' 'No App comment, no checkbox: nothing can merge it.'
}

option_s09_result() {
    printf '%s' 'No App comment and no checkbox here: they only exist on the pull requests `release/*` -> `@DEFAULT@`.'
}

# app_comment <number>: "<comment id> <head of its marker>" of the App's comment, if any
app_comment() {
    gh api --paginate "repos/$REPO/issues/$1/comments?per_page=100" \
        --jq ".[] | select(.user.login == \"${FF_APP_SLUG}[bot]\" and (.body | startswith(\"<!-- a14-fast-forward\"))) | \"\(.id) \(.body | capture(\"head=(?<sha>[0-9a-f]+)\").sha)\"" | head -n 1
}

# option_make_stale <number> <head> <parent>: makes the App's comment look made for the parent commit
# (the race of S11: a push between the rendering of the comment and the tick). Waits for the
# Fast-forward check workflow to post (or reset) the comment for the head first.
option_make_stale() {
    local comment='' id marker body attempt

    if [ -z "${FF_APP_SLUG:-}" ]
    then
        warn "S11: only the App can edit its comment: run ./$SCRIPT_NAME scenarios (without --local) to make it stale."
        return 0
    fi

    for attempt in $(seq 1 36)
    do
        comment=$(app_comment "$1")
        id=${comment% *}
        marker=${comment#* }

        if [ -n "$comment" ] && [ "$marker" = "$3" ]
        then
            return 0
        fi

        if [ -n "$comment" ] && [ "$marker" = "$2" ]
        then
            body=$(gh api "repos/$REPO/issues/comments/$id" --jq .body)
            gh api -X PATCH "repos/$REPO/issues/comments/$id" -f body="${body//$2/$3}" --silent
            log "S11: the App's comment now looks made for ${3:0:7} (the head is ${2:0:7})"
            return 0
        fi

        sleep 5
    done

    warn "S11: the App's comment for ${2:0:7} did not show up in 3 minutes: run ./$SCRIPT_NAME scenarios again."
}

option_ensure_stale() {
    local comment marker

    if [ -z "${FF_APP_SLUG:-}" ]
    then
        # Without the App's login (status, --local), the comment cannot be found: trust it
        return 0
    fi

    comment=$(app_comment "$1")
    marker=${comment#* }

    if [ "$marker" != "$S_PARENT" ] && need 'make the App'"'"'s comment stale again'
    then
        option_make_stale "$1" "$S_HEAD" "$S_PARENT"
    fi
}

option_text() {
    case $1 in
        s11) cat <<'EOF'
### What this covers

The App's comment carries the head it was made for, and a tick on a stale comment is refused: you
saw the box for one commit, someone pushed another one before you ticked. Here, the comment was
made for `@PARENT@`, the previous commit of `@BRANCH@`, and the head is `@HEAD@`: the race is
simulated by the *Demo scenarios* workflow, which edited the App's comment.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- Refused: "The pull request head moved since this comment was made for `@PARENT@`...". The App's comment is made again for the current head `@HEAD@`, with the box unticked.
- Then tick the box again: fast-forwarded, as in S01.
- If you do not merge it, `./@SCRIPT@ scenarios` makes the comment stale again.
EOF
        ;;
    esac
}

option_readme_how() {
    cat <<'EOF'
On every pull request `release/X.Y.Z` -> `__DEFAULT_BRANCH__`, the App posts a comment with a
checkbox:

```
- [ ] Fast-forward now
```

A person with write access ticks it. Ticking edits the comment, which triggers the *Fast-forward*
workflow (`issue_comment` edited): it checks everything, moves `__DEFAULT_BRANCH__` to the head of
the release, and rewrites the comment with the result. A refusal lists every reason, and gives
the checkbox back (unticked) when a new tick can succeed without a push.

The comment carries the head it was made for (`<!-- a14-fast-forward head=... -->`): a tick on a
comment made for an older head is refused (S11).
EOF
}

option_readme_manual() {
    cat <<'EOF'
- **Changes requested**: a second person with write access requests changes on S01, then you
  tick the box: refused, "1 reviewer(s) requested changes".
- **Person without the right to merge**: someone with read or triage access cannot edit the
  App's comment, so cannot tick. Alone, set the variable `FF_MERGERS` to another login
  (Settings > Secrets and variables > Actions > Variables), then tick: refused, "not listed in
  FF_MERGERS". Delete the variable afterwards.
- **Fork**: a pull request from a fork to `__DEFAULT_BRANCH__` gets a failing `Fast-forward` check
  and no checkbox.
- **Copied marker**: a person who pastes the App's comment (marker and checkbox) into a comment
  of their own, then ticks it: ignored, only the App's comment counts.
EOF
}
