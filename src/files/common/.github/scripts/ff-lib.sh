# shellcheck shell=bash disable=SC2034
# Fast-forward library: the checks and the move of the default branch, shared by the steps of
# the Fast-forward workflow. Sourced, never run.
#
# Needs: GH_TOKEN (the App token), REPO (owner/name), DEFAULT_BRANCH, FF_APP_ID.
# Optional: REQUIRED_APPROVALS (default 0), MERGERS (comma-separated logins allowed to merge).
#
# Every check that fails adds a line to FF_REASONS (Markdown list), so that a refusal gives all
# the reasons at once. FF_RETRY is "no" when a new attempt cannot succeed without a push.

FF_CHECK_NAME='Fast-forward'
FF_REASONS=''
FF_RETRY=yes

ff_reason() {
    FF_REASONS+="- $1"$'\n'
}

# ff_load_pr <number>: the PR_* and HEAD_*/BASE_* variables, and CHECK_ID (the Fast-forward check run of the head)
ff_load_pr() {
    local pull

    pull=$(gh api "repos/$REPO/pulls/$1")
    PR_NUMBER=$1
    PR_STATE=$(jq -r .state <<< "$pull")
    PR_MERGED=$(jq -r .merged <<< "$pull")
    PR_DRAFT=$(jq -r .draft <<< "$pull")
    PR_AUTHOR=$(jq -r .user.login <<< "$pull")
    PR_URL=$(jq -r .html_url <<< "$pull")
    BASE_REF=$(jq -r .base.ref <<< "$pull")
    HEAD_REF=$(jq -r .head.ref <<< "$pull")
    HEAD_SHA=$(jq -r .head.sha <<< "$pull")
    HEAD_REPO=$(jq -r '.head.repo.full_name // ""' <<< "$pull")
    CHECK_ID=$(gh api "repos/$REPO/commits/$HEAD_SHA/check-runs?check_name=$FF_CHECK_NAME&app_id=$FF_APP_ID" --jq '.check_runs[0].id // empty')

    printf 'PR #%s %s -> %s, head %s (%s)\n' "$PR_NUMBER" "$HEAD_REF" "$BASE_REF" "$HEAD_SHA" "$PR_STATE"
}

# ff_gate: is it a pull request that can ever be fast-forwarded? (open, same repository, release/* -> default branch)
ff_gate() {
    FF_REASONS=''
    FF_RETRY=no

    if [ "$PR_MERGED" = true ]
    then
        ff_reason "The pull request is already merged."
    elif [ "$PR_STATE" != open ]
    then
        ff_reason "The pull request is $PR_STATE."
    elif [ "$HEAD_REPO" != "$REPO" ]
    then
        ff_reason 'Fork pull requests cannot be fast-forwarded.'
    elif [ "$BASE_REF" != "$DEFAULT_BRANCH" ] || [[ $HEAD_REF != release/* ]]
    then
        ff_reason "Only a pull request \`release/*\` -> \`$DEFAULT_BRANCH\` is fast-forwarded (this one is \`$HEAD_REF\` -> \`$BASE_REF\`)."
    fi

    [ -z "$FF_REASONS" ]
}

# ff_conditions <login>: may <login> fast-forward the pull request now?
ff_conditions() {
    local clicker=$1 permission reviews decision approvals changes unresolved failing statuses base_sha relation required=${REQUIRED_APPROVALS:-0}

    FF_REASONS=''
    FF_RETRY=yes

    if [ "$PR_DRAFT" = true ]
    then
        ff_reason 'The pull request is a draft: mark it ready for review first.'
    fi

    # The person: write access at least, and listed in MERGERS when it is set
    permission=$(gh api "repos/$REPO/collaborators/$clicker/permission" --jq .permission 2>/dev/null || printf 'none')

    case $permission in
        admin|maintain|write)
            if [ -n "${MERGERS:-}" ] && [[ ",$MERGERS," != *",$clicker,"* ]]
            then
                ff_reason "@$clicker may not merge ($permission access, but not listed in FF_MERGERS)."
            fi
        ;;
        *)
            ff_reason "@$clicker may not merge ($permission access)."
        ;;
    esac

    # Approvals: latest opinionated review of each writer, the author excluded; no change requested; every thread resolved
    reviews=$(gh api graphql -F owner="${REPO%/*}" -F name="${REPO#*/}" -F number="$PR_NUMBER" -f query='
        query($owner: String!, $name: String!, $number: Int!) {
            repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                    reviewDecision
                    latestOpinionatedReviews(first: 100, writersOnly: true) { nodes { state author { login } } }
                    reviewThreads(first: 100) { nodes { isResolved } }
                }
            }
        }')
    decision=$(jq -r '.data.repository.pullRequest.reviewDecision // "none"' <<< "$reviews")
    approvals=$(jq --arg author "$PR_AUTHOR" '[.data.repository.pullRequest.latestOpinionatedReviews.nodes[] | select(.state == "APPROVED" and .author.login != $author)] | length' <<< "$reviews")
    changes=$(jq '[.data.repository.pullRequest.latestOpinionatedReviews.nodes[] | select(.state == "CHANGES_REQUESTED")] | length' <<< "$reviews")
    unresolved=$(jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not)] | length' <<< "$reviews")
    FF_APPROVALS=$approvals
    FF_DECISION=$decision

    printf 'Reviews: %s approval(s) of %s required, %s change request(s), %s unresolved thread(s), reviewDecision %s\n' "$approvals" "$required" "$changes" "$unresolved" "$decision"

    if [ "$approvals" -lt "$required" ]
    then
        ff_reason "$required approval(s) required, $approvals found."
    fi

    if [ "$changes" -gt 0 ]
    then
        ff_reason "$changes reviewer(s) requested changes."
    fi

    if [ "$unresolved" -gt 0 ]
    then
        ff_reason "$unresolved review thread(s) unresolved."
    fi

    # CI: every other check run of the head completed without failing, and no failing or pending commit status
    failing=$(gh api --paginate "repos/$REPO/commits/$HEAD_SHA/check-runs?per_page=100" \
        --jq ".check_runs[] | select(.name != \"$FF_CHECK_NAME\") | select(.status != \"completed\" or ((.conclusion | IN(\"success\", \"neutral\", \"skipped\")) | not)) | \"\(.name) (\(.status) \(.conclusion // \"\"))\"")
    statuses=$(gh api "repos/$REPO/commits/$HEAD_SHA/status" --jq 'if .total_count == 0 then "none" else .state end')

    if [ -n "$failing" ]
    then
        ff_reason "CI not green: $(paste -sd ',' - <<< "$failing" | sed 's/,/, /g')."
    fi

    if [ "$statuses" != none ] && [ "$statuses" != success ]
    then
        ff_reason "Commit statuses are $statuses."
    fi

    # Fast-forward only: the base must be an ancestor of the head
    base_sha=$(gh api "repos/$REPO/git/ref/heads/$BASE_REF" --jq .object.sha)
    relation=$(gh api "repos/$REPO/compare/$base_sha...$HEAD_SHA" --jq .status)

    case $relation in
        ahead) ;;
        identical)
            ff_reason "\`$HEAD_REF\` is already \`$BASE_REF\`: nothing to merge."
            FF_RETRY=no
        ;;
        *)
            ff_reason "\`$BASE_REF\` has commits that \`$HEAD_REF\` lacks ($relation): rebase \`$HEAD_REF\` onto \`$BASE_REF\` and push."
            FF_RETRY=no
        ;;
    esac

    [ -z "$FF_REASONS" ]
}

# ff_move: moves the base to the head. force=false: GitHub refuses anything but a fast-forward,
# even if the base moved since ff_conditions
ff_move() {
    local output

    BASE_SHA=$(gh api "repos/$REPO/git/ref/heads/$BASE_REF" --jq .object.sha)

    if ! output=$(gh api -X PATCH "repos/$REPO/git/refs/heads/$BASE_REF" -f sha="$HEAD_SHA" -F force=false 2>&1)
    then
        FF_REASONS=''
        FF_RETRY=no
        ff_reason "GitHub refused to move \`$BASE_REF\` to \`$HEAD_SHA\`: $output"
        return 1
    fi

    printf '%s moved from %s to %s\n' "$BASE_REF" "$BASE_SHA" "$HEAD_SHA"
}

# ff_complete_check <conclusion> <title> <summary>: completes the Fast-forward check run of the head, if any
ff_complete_check() {
    printf '### %s\n\n%s\n' "$2" "$3" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

    if [ -z "${CHECK_ID:-}" ]
    then
        return 0
    fi

    jq -n --arg conclusion "$1" --arg title "$2" --arg summary "$3" \
        '{ status: "completed", conclusion: $conclusion, output: { title: $title, summary: $summary } }' \
        | gh api -X PATCH "repos/$REPO/check-runs/$CHECK_ID" --input - --silent
}

# ff_wait_merged: waits (one minute at most) for GitHub to mark the pull request as merged
ff_wait_merged() {
    local attempt

    PR_MERGED=false

    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12
    do
        PR_MERGED=$(gh api "repos/$REPO/pulls/$PR_NUMBER" --jq .merged)

        if [ "$PR_MERGED" = true ]
        then
            break
        fi

        sleep 5
    done

    printf 'Marked as merged by GitHub: %s (after about %s s)\n' "$PR_MERGED" "$(( (attempt - 1) * 5 ))"
}
