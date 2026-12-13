
# ================================================================ Option 1 (src/option-comment.sh)

OPTION_TITLE='option 1, the /fast-forward (or /merge) comment'
OPTION_SHORT='merged by commenting /fast-forward (or /merge) on its pull request'
SCRIPT_NAME=ff-comment.sh
DEFAULT_REPO_NAME=ff-demo-comment
OPTION_SCENARIOS='s01 s02 s03 s04 s05 s06 s07 s08 s09 s10 s11 s12 s13 s14'

option_trigger() {
    printf '%s' 'Comment `/fast-forward` on this pull request (alone on the first line).'
}

option_where_ok() {
    printf '%s' 'The workflow reacts 👀 then 🚀 to your comment, and replies with what it did.'
}

option_where_refused() {
    printf '%s' 'The workflow reacts 👀 then 😕 to your comment, and replies with every reason; the `Fast-forward` check shows them too.'
}

option_retry() {
    printf '%s' 'comment `/fast-forward` again'
}

option_s08_step() {
    printf '%s' 'Comment `/fast-forward` on this pull request.'
}

option_s08_result() {
    printf '%s' 'Your comment gets 😕 and a reply: "Only a pull request `release/*` -> `@DEFAULT@` is fast-forwarded".'
}

option_s09_result() {
    printf '%s' 'Commenting `/merge` here instead is refused (😕 and a reply): the command only handles `release/*` -> `@DEFAULT@`.'
}

# S11: nothing to prepare (the description gives the previous commit)
option_make_stale() { :; }
option_ensure_stale() { :; }

option_text() {
    case $1 in
        s11) cat <<'EOF'
### What this covers

`/fast-forward <sha>` names the commit you checked: the merge is refused if the head is not that
commit anymore (someone pushed while you were reviewing). Here, you name `@PARENT@`, the previous
commit of `@BRANCH@`: as if a commit had been pushed after your review.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. Comment `/fast-forward @PARENT@`.

### Expected result

- Refused: "The head moved: you asked for `@PARENT@`, the head of `@BRANCH@` is now `@HEAD@`...". @WHERE_REFUSED@
- Then comment `/fast-forward @HEAD@` (the current head): fast-forwarded, as in S01.
EOF
        ;;
        s12) cat <<'EOF'
### What this covers

`/merge` is an alias of `/fast-forward`, for the people who type it out of habit: it does the
same fast-forward, never a GitHub merge.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. Comment `/merge` on this pull request.

### Expected result

- As in S01: `@DEFAULT@` moves to the head of `@BRANCH@` (same SHAs), this pull request is **Merged**, and the tag `@VERSION@` is created. @WHERE_OK@
EOF
        ;;
        s13) cat <<'EOF'
### What this covers

Only a comment whose **first line is exactly the command** triggers the fast-forward: a command
in a sentence, after other words, or quoted, does nothing. This pull request is otherwise ready.

### What to do

1. Comment `Looks good, I will /merge it after the demo`.
1. Comment `/merge please`.
1. Quote-reply to a comment that contains `/fast-forward` (the first line of your reply is `> /fast-forward`).

### Expected result

- Nothing happens for any of them: no reaction, no reply, no merge (the `Fast-forward` workflow is skipped, or ends without doing anything).
- A real `/merge` alone on the first line would merge this pull request (then `./@SCRIPT@ scenarios` recreates S13).
EOF
        ;;
        s14) cat <<'EOF'
### What this covers

Only a **new** comment is a command: editing an existing comment into `/fast-forward` does
nothing, so that an edit (or a typo fixed later) never merges by surprise. This pull request is
otherwise ready.

### What to do

1. Comment `LGTM`.
1. Edit that comment, and replace its text with `/fast-forward`.

### Expected result

- Nothing happens: no reaction, no reply, no merge (the workflow only listens to created comments).
- A new `/fast-forward` comment would merge this pull request (then `./@SCRIPT@ scenarios` recreates S14).
EOF
        ;;
    esac
}

option_readme_how() {
    cat <<'EOF'
On the pull request `release/X.Y.Z` -> `__DEFAULT_BRANCH__`, a person with write access comments:

```
/fast-forward
```

(or `/merge`, an alias), alone on the first line of a **new** comment. `/fast-forward <sha>` also
checks that the head of the release is still that commit (7 to 40 characters).

The *Fast-forward* workflow (`issue_comment` created) reacts 👀, checks everything, moves
`__DEFAULT_BRANCH__` to the head of the release, reacts 🚀 and replies; or reacts 😕 and replies
with every reason. A command in a sentence, a quote, or an edited comment is ignored: typing a
command on purpose is hard to do by accident, unlike a click.
EOF
}

option_readme_manual() {
    cat <<'EOF'
- **Changes requested**: a second person with write access requests changes on S01, then you
  comment `/fast-forward`: refused, "1 reviewer(s) requested changes".
- **Person without the right to merge**: someone with read or triage access comments
  `/fast-forward`: refused, "may not merge". Alone, set the variable `FF_MERGERS` to another login
  (Settings > Secrets and variables > Actions > Variables), then comment: refused, "not listed in
  FF_MERGERS". Delete the variable afterwards.
- **Fork**: a pull request from a fork to `__DEFAULT_BRANCH__` gets a failing `Fast-forward` check,
  and `/fast-forward` is refused ("Fork pull requests cannot be fast-forwarded").
- **Review comment**: `/fast-forward` written as a comment on a line of the diff (a review
  comment) is ignored: only the comments of the Conversation tab are commands.
EOF
}
