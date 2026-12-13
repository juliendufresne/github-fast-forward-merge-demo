
# ================================================================ Common part (src/common.sh)

set -euo pipefail
# bash >= 5.2: a `&` in the replacement of ${var//pattern/replacement} would insert the match
shopt -u patsub_replacement 2>/dev/null || true

ALL_SCENARIOS='s01 s02 s03 s04 s05 s06 s07 s08 s09 s10 s11 s12 s13 s14 s15 s16'
ENVIRONMENT=fast-forward
RULESET_PROTECT=default-branch-protect
RULESET_FAST_FORWARD=default-branch-fast-forward-only
RULESET_RELEASE=release-branches
SCENARIO_WORKFLOW=demo-scenarios.yaml
SLOW_MINUTES=30
APP_PERMISSIONS='checks contents issues pull_requests workflows'
CONFIG_FILE=${XDG_CONFIG_HOME:-$HOME/.config}/ff-demo/app.env

ASSUME_YES=no
DRY_RUN=no
REPO=''
OWNER=''
DEFAULT_BRANCH=''
APPROVALS=0
WORK=''

# ---------------------------------------------------------------- Output and prompts

if [ -t 2 ]
then
    C_BOLD=$'\033[1m' C_BLUE=$'\033[1;34m' C_YELLOW=$'\033[1;33m' C_RED=$'\033[1;31m' C_GREEN=$'\033[1;32m' C_OFF=$'\033[0m'
else
    C_BOLD='' C_BLUE='' C_YELLOW='' C_RED='' C_GREEN='' C_OFF=''
fi

step() { printf '\n%s==> %s%s\n' "$C_BLUE" "$*" "$C_OFF" >&2; }
log() { printf '    %s\n' "$*" >&2; }
ok() { printf '    %sOK%s %s\n' "$C_GREEN" "$C_OFF" "$*" >&2; }
warn() { printf '%sWarning:%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
die() { printf '%sError:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

has_tty() { { : < /dev/tty; } 2>/dev/null; }

# ask <variable> <prompt> [default]
ask() {
    local __prompt=$2 __default=${3:-} __answer=''

    has_tty || die "Cannot ask \"$2\" without a terminal: pass it as an option."

    if [ -n "$__default" ]
    then
        __prompt+=" [$__default]"
    fi

    printf '%s%s:%s ' "$C_BOLD" "$__prompt" "$C_OFF" > /dev/tty
    IFS= read -r __answer < /dev/tty || true
    printf -v "$1" '%s' "${__answer:-$__default}"
}

# confirm <question> [default y|n]
confirm() {
    local answer

    if [ "$ASSUME_YES" = yes ]
    then
        return 0
    fi

    ask answer "$1 (y/n)" "${2:-y}"

    case $answer in
        y|Y|yes|Yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

pause() {
    local answer

    has_tty || die 'This step needs you: run the script in a terminal.'
    printf '%s%s%s ' "$C_BOLD" "${1:-Press Enter when it is done}" "$C_OFF" > /dev/tty
    IFS= read -r answer < /dev/tty || true
}

# ---------------------------------------------------------------- Usage

usage() {
    cat <<EOF
$SCRIPT_NAME - $OPTION_TITLE

Creates a GitHub repository that demonstrates merging release branches into the default
branch by fast-forward (linear history, commits never rewritten, GitHub's merge buttons greyed
out): a release is $OPTION_SHORT.
Every scenario is created as a pull request (or an issue) that says what to do and what to expect.

Usage:
  ./$SCRIPT_NAME create [OWNER/]NAME [options]   Create and set up the demo repository
  ./$SCRIPT_NAME status [--repo OWNER/NAME]      List the scenarios: ok, missing or used
  ./$SCRIPT_NAME scenarios [--repo OWNER/NAME] [--local]
                                    Recreate the missing or used scenarios
  ./$SCRIPT_NAME set-approvals N [--repo OWNER/NAME]
                                    Change the number of required approvals (default 0)
  ./$SCRIPT_NAME help               Show this help

Options of create (OWNER and NAME are asked when missing):
  --owner LOGIN          User or organization that owns the repository
  --name NAME            Repository name (default: $DEFAULT_REPO_NAME)
  --public, --private    Visibility (default: public for a user, private for an organization)
  --approvals N          Required approvals (default 0)
  --default-branch NAME  Default branch (default: master)
  --dir DIR              Local clone to create (default: ./NAME)
  --yes                  Do not ask for confirmations (the GitHub App steps still wait for you)

Options of scenarios:
  --local                Apply the scenarios from here, with your own gh token, instead of
                         running the Demo scenarios workflow. The pull requests are then
                         yours (you cannot approve them), and S11 cannot be made stale.

Without --repo, the repository is the one of the git remote "origin" of the current directory.

Environment:
  GITHUB_HOST    SSH host of the git remote, e.g. github.com-simplis for an SSH alias of
                 ~/.ssh/config: the remote is then git@github.com-simplis:OWNER/NAME.git.
                 The GitHub API is always github.com. Without it, gh's git_protocol is used.
  FF_APP_ID, FF_APP_PRIVATE_KEY_FILE
                 The GitHub App and its private key (.pem), instead of asking.

Examples:
  GITHUB_HOST=github.com-simplis ./$SCRIPT_NAME create my-org/$DEFAULT_REPO_NAME --private
  ./$SCRIPT_NAME status
  ./$SCRIPT_NAME set-approvals 1
EOF
}

# ---------------------------------------------------------------- Tools and context

require_tools() {
    local tool tools missing='' version major minor scopes

    for tool in "$@"
    do
        if ! command -v "$tool" > /dev/null 2>&1
        then
            missing+=" $tool"
        fi
    done

    if [ -n "$missing" ]
    then
        die "Missing tool(s):$missing. Install them (macOS: brew install$missing) and run again."
    fi

    version=$(gh --version | head -n 1 | sed -E 's/^[^0-9]*([0-9]+)\.([0-9]+).*/\1 \2/')
    major=${version% *}
    minor=${version#* }

    if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 40 ]; }
    then
        die "gh $major.$minor is too old: 2.40 or later is needed (brew upgrade gh)."
    fi

    if [ -z "${GH_TOKEN:-}" ] && ! gh auth status --hostname github.com > /dev/null 2>&1
    then
        die 'gh is not logged in to github.com: run "gh auth login" first.'
    fi

    # A classic token lists its scopes; a fine-grained one (or an App token) does not. Pushing
    # workflow files over HTTPS (gh as git credential helper) needs "workflow"; over SSH, it does not.
    scopes=''

    if [ -z "${GITHUB_ACTIONS:-}" ]
    then
        scopes=$(gh api -i user 2>/dev/null | tr -d '\r' | sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: //p' || true)
    fi

    tools=repo

    if [[ $(remote_url OWNER/NAME) == https://* ]]
    then
        tools+=' workflow'
    fi

    if [ -n "$scopes" ]
    then
        for tool in $tools
        do
            if [[ ", $scopes," != *", $tool,"* ]]
            then
                die "Your gh token lacks the \"$tool\" scope: run \"gh auth refresh -h github.com -s $tool\"."
            fi
        done
    fi
}

# require_git_access: with an SSH remote, checks that the SSH key is accepted by GitHub before
# anything is pushed (a git@github.com remote without a key for github.com fails at the push)
require_git_access() {
    local url host output login

    [ "${GIT_ACCESS_CHECKED:-no}" = yes ] && return 0

    url=$(remote_url OWNER/NAME)

    if [[ $url != git@* ]]
    then
        GIT_ACCESS_CHECKED=yes
        return 0
    fi

    host=${url#git@}
    host=${host%%:*}

    # GitHub ends the session with exit code 1 even when it accepts the key
    output=$(ssh -T -o BatchMode=yes -o ConnectTimeout=15 "git@$host" 2>&1 < /dev/null || true)

    if [[ $output != *'successfully authenticated'* ]]
    then
        printf '%s\n' "$output" | sed 's/^/    /' >&2
        die "SSH to git@$host is refused. Set GITHUB_HOST to the alias of ~/.ssh/config that holds your GitHub key (e.g. GITHUB_HOST=github.com-personal ./$SCRIPT_NAME ...), or switch gh to HTTPS (gh config set git_protocol https -h github.com)."
    fi

    login=$(sed -nE 's/^Hi ([^!]+)!.*/\1/p' <<< "$output" | head -n 1)

    if [ -n "$login" ] && [ -n "${OWNER:-}" ] && [ "${OWNER_TYPE:-}" = User ] && [ "$login" != "$OWNER" ]
    then
        warn "SSH to git@$host authenticates as $login, not $OWNER: the push may be refused (set GITHUB_HOST to the right alias)."
    fi

    ok "SSH to git@$host accepted${login:+ (as $login)}"
    GIT_ACCESS_CHECKED=yes
}

require_git_identity() {
    if [ -z "$(git config user.name || true)" ] || [ -z "$(git config user.email || true)" ]
    then
        die 'git has no user.name or user.email: set them (git config --global user.name ..., user.email ...).'
    fi
}

# gh_value <path> <jq filter> <default>: the value, or the default when the request fails (gh prints
# the error body on stdout)
gh_value() {
    local value

    if value=$(gh api "$1" --jq "$2" 2>/dev/null) && [ -n "$value" ]
    then
        printf '%s' "$value"
    else
        printf '%s' "$3"
    fi
}

# remote_url <owner/name>: the git URL to clone and push
remote_url() {
    local protocol

    if [ -n "${GITHUB_ACTIONS:-}" ] && [ -n "${GH_TOKEN:-}" ]
    then
        printf 'https://x-access-token:%s@github.com/%s.git' "$GH_TOKEN" "$1"
    elif [ -n "${GITHUB_HOST:-}" ]
    then
        printf 'git@%s:%s.git' "$GITHUB_HOST" "$1"
    else
        protocol=$(gh config get git_protocol -h github.com 2>/dev/null || true)

        if [ "$protocol" = ssh ]
        then
            printf 'git@github.com:%s.git' "$1"
        else
            printf 'https://github.com/%s.git' "$1"
        fi
    fi
}

# repo_from_remote: owner/name of the remote "origin" of the current directory
repo_from_remote() {
    local url path

    url=$(git remote get-url origin 2>/dev/null) || return 1
    url=${url%.git}
    url=${url%/}

    if [[ $url == *://* ]]
    then
        path=${url#*://}
        path=${path#*/}
    else
        path=${url#*:}
    fi

    [[ $path =~ ([^/]+/[^/]+)$ ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}

# resolve_repo [owner/name]: REPO, OWNER, DEFAULT_BRANCH, APPROVALS of an existing demo repository
resolve_repo() {
    REPO=${1:-${GITHUB_REPOSITORY:-}}

    if [ -z "$REPO" ]
    then
        REPO=$(repo_from_remote) || die 'No repository: pass --repo OWNER/NAME, or run from a clone of the demo repository.'
    fi

    OWNER=${REPO%/*}
    DEFAULT_BRANCH=$(gh api "repos/$REPO" --jq .default_branch 2>/dev/null) || die "Repository $REPO not found (or gh cannot see it)."
    APPROVALS=${FF_REQUIRED_APPROVALS:-}

    if [ -z "$APPROVALS" ]
    then
        APPROVALS=$(gh_value "repos/$REPO/actions/variables/FF_REQUIRED_APPROVALS" .value 0)
    fi

    [[ $APPROVALS =~ ^[0-9]+$ ]] || APPROVALS=0
}

# ---------------------------------------------------------------- GitHub App

app_b64url() {
    openssl base64 -A | tr '+/' '-_' | tr -d '='
}

app_jwt() {
    local now header payload signature

    now=$(date +%s)
    header=$(printf '{"alg":"RS256","typ":"JWT"}' | app_b64url)
    payload=$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$APP_ID" | app_b64url)
    signature=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$APP_PEM" 2>/dev/null | app_b64url)
    [ -n "$signature" ] || return 1
    printf '%s.%s.%s' "$header" "$payload" "$signature"
}

# app_api <path>: GET as the App (JWT); the body is in APP_API_BODY; fails on an HTTP error
app_api() {
    local jwt response status

    APP_API_BODY='{"message":"Cannot sign with the private key"}'
    jwt=$(app_jwt) || return 1
    response=$(curl -sS -w '\n%{http_code}' \
        -H "Authorization: Bearer $jwt" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        "https://api.github.com$1") || return 1
    status=${response##*$'\n'}
    APP_API_BODY=${response%$'\n'*}
    [ "$status" -ge 200 ] && [ "$status" -lt 300 ]
}

# app_missing_permissions <json with .permissions>: the required permissions that are not "write"
app_missing_permissions() {
    local permission missing=''

    for permission in $APP_PERMISSIONS
    do
        if [ "$(jq -r --arg p "$permission" '.permissions[$p] // "none"' <<< "$1")" != write ]
        then
            missing+=" $permission"
        fi
    done

    printf '%s' "${missing# }"
}

app_settings_url() {
    if [ "$APP_OWNER_TYPE" = Organization ]
    then
        printf 'https://github.com/organizations/%s/settings/apps/%s' "$APP_OWNER" "$APP_SLUG"
    else
        printf 'https://github.com/settings/apps/%s' "$APP_SLUG"
    fi
}

# app_verify: APP_ID and APP_PEM sign in, and the App has the permissions; sets APP_SLUG, APP_CLIENT_ID, APP_OWNER
app_verify() {
    local missing

    if [ ! -f "$APP_PEM" ]
    then
        warn "No file $APP_PEM."
        return 1
    fi

    if ! [[ $APP_ID =~ ^[0-9]+$ ]]
    then
        warn "The App ID is a number (\"App ID\" at the top of the App's page), not \"$APP_ID\"."
        return 1
    fi

    if ! app_api /app
    then
        warn "GitHub refused the App ID $APP_ID with this key: $(jq -r '.message // .' <<< "$APP_API_BODY" 2>/dev/null || printf '%s' "$APP_API_BODY")"
        return 1
    fi

    APP_SLUG=$(jq -r .slug <<< "$APP_API_BODY")
    APP_CLIENT_ID=$(jq -r .client_id <<< "$APP_API_BODY")
    APP_OWNER=$(jq -r .owner.login <<< "$APP_API_BODY")
    APP_OWNER_TYPE=$(jq -r .owner.type <<< "$APP_API_BODY")
    missing=$(app_missing_permissions "$APP_API_BODY")

    if [ -n "$missing" ]
    then
        warn "The App $APP_SLUG lacks \"Read and write\" on: $missing. Set them in $(app_settings_url)/permissions, then save."
        return 1
    fi

    if [ "$(printf '%s' "$APP_OWNER" | tr 'A-Z' 'a-z')" != "$(printf '%s' "$OWNER" | tr 'A-Z' 'a-z')" ]
    then
        warn "The App belongs to $APP_OWNER, not to $OWNER: it can only be installed on $OWNER if it is public (\"Any account\")."
    fi

    ok "GitHub App $APP_SLUG (ID $APP_ID, client ID $APP_CLIENT_ID, owner $APP_OWNER)"
}

app_guide() {
    local base name query

    if [ "$OWNER_TYPE" = Organization ]
    then
        base="https://github.com/organizations/$OWNER/settings/apps/new"
    else
        base='https://github.com/settings/apps/new'
    fi

    name=$(printf 'ff-demo-%s' "$OWNER" | tr 'A-Z' 'a-z' | cut -c 1-34)
    query="name=$name&description=$(jq -rn '"Fast-forward merges of release branches (demo)" | @uri')&url=https://github.com/$OWNER&public=false&webhook_active=false"
    query+='&checks=write&contents=write&issues=write&pull_requests=write&workflows=write'

    cat >&2 <<EOF

${C_BOLD}Create the GitHub App that moves $DEFAULT_BRANCH${C_OFF} (the only actor allowed to bypass its
"Restrict updates" rule). One App can serve several demo repositories: if you already created
one for another demo, skip these steps and give its ID and key below.

  1. Open this link, which fills most of the form:
       $base?$query
     (or open $base and fill it by hand).
  2. GitHub App name: a unique name, e.g. $name.
  3. Homepage URL: any URL, e.g. https://github.com/$OWNER
  4. Webhook: untick "Active".
  5. Repository permissions, all "Read and write": Checks, Contents, Issues, Pull requests,
     Workflows (Metadata becomes "Read-only" by itself).
  6. Where can this GitHub App be installed: "Only on this account".
  7. Click "Create GitHub App", and note the "App ID" at the top of the page.
  8. In "Private keys", click "Generate a private key": a .pem file is downloaded.

EOF
}

app_load_config() {
    local key value

    SAVED_APP_ID=''
    SAVED_APP_PEM=''

    if [ -f "$CONFIG_FILE" ]
    then
        while IFS='=' read -r key value
        do
            case $key in
                APP_ID) SAVED_APP_ID=$value ;;
                APP_PEM) SAVED_APP_PEM=$value ;;
            esac
        done < "$CONFIG_FILE"
    fi
}

app_save_config() {
    mkdir -p "$(dirname "$CONFIG_FILE")"
    printf 'APP_ID=%s\nAPP_PEM=%s\n' "$APP_ID" "$APP_PEM" > "$CONFIG_FILE"
    log "Saved in $CONFIG_FILE for the next demo repositories."
}

app_setup() {
    local default_pem

    step 'GitHub App'
    app_load_config
    APP_ID=${FF_APP_ID:-}
    APP_PEM=${FF_APP_PRIVATE_KEY_FILE:-}

    if [ -z "$APP_ID" ] && [ -n "$SAVED_APP_ID" ] && confirm "Use the GitHub App $SAVED_APP_ID (key $SAVED_APP_PEM) of a previous run?" y
    then
        APP_ID=$SAVED_APP_ID
        APP_PEM=$SAVED_APP_PEM
    fi

    if [ -z "$APP_ID" ]
    then
        app_guide
        pause 'Press Enter once the App is created and its key downloaded'
    fi

    while :
    do
        if [ -z "$APP_ID" ]
        then
            ask APP_ID 'App ID'
        fi

        if [ -z "$APP_PEM" ]
        then
            # shellcheck disable=SC2012
            default_pem=$(ls -t "$HOME"/Downloads/*.private-key.pem 2>/dev/null | head -n 1 || true)
            ask APP_PEM 'Private key file (.pem)' "$default_pem"
        fi

        APP_PEM=${APP_PEM/#\~/$HOME}

        if app_verify
        then
            break
        fi

        if [ -n "${FF_APP_ID:-}" ] && [ "$ASSUME_YES" = yes ]
        then
            die 'The GitHub App given by FF_APP_ID and FF_APP_PRIVATE_KEY_FILE is not usable.'
        fi

        log 'Fix it (or give another App), then answer again.'
        APP_ID=''
        APP_PEM=''
    done

    app_save_config
}

app_installation_url() {
    if [ "$OWNER_TYPE" = Organization ]
    then
        printf 'https://github.com/organizations/%s/settings/installations/%s' "$OWNER" "$1"
    else
        printf 'https://github.com/settings/installations/%s' "$1"
    fi
}

# app_install: the App is installed on REPO, with the permissions accepted
app_install() {
    local installation_id='' repo_id missing

    step "Install the GitHub App $APP_SLUG on $REPO"

    while ! app_api "/repos/$REPO/installation"
    do
        if app_api /app/installations
        then
            installation_id=$(jq -r --arg owner "$(printf '%s' "$OWNER" | tr 'A-Z' 'a-z')" \
                '.[] | select((.account.login | ascii_downcase) == $owner) | .id' <<< "$APP_API_BODY" | head -n 1)
        fi

        if [ -n "$installation_id" ]
        then
            # Works with some tokens only (a classic personal access token): else, by hand
            repo_id=$(gh api "repos/$REPO" --jq .id)

            if gh api -X PUT "user/installations/$installation_id/repositories/$repo_id" --silent 2>/dev/null
            then
                log "Added $REPO to the installation $installation_id."
                sleep 2
                continue
            fi

            cat >&2 <<EOF

The App is installed on $OWNER, but not on $REPO. Add it:
  1. Open $(app_installation_url "$installation_id")
  2. Repository access: "Only select repositories", add $REPO (or "All repositories").
  3. Click "Save".

EOF
        else
            cat >&2 <<EOF

Install the App on $REPO:
  1. Open https://github.com/apps/$APP_SLUG/installations/new
  2. Choose the account $OWNER.
  3. "Only select repositories": $REPO.
  4. Click "Install".

EOF
        fi

        pause 'Press Enter once it is done'
    done

    installation_id=$(jq -r .id <<< "$APP_API_BODY")

    while :
    do
        missing=$(app_missing_permissions "$APP_API_BODY")

        if [ -z "$missing" ]
        then
            break
        fi

        warn "The installation has not accepted \"Read and write\" on: $missing."
        log "Open $(app_installation_url "$installation_id") and accept the new permissions (\"Review request\")."
        pause 'Press Enter once it is done'
        app_api "/repos/$REPO/installation" || true
    done

    ok "Installed on $REPO (installation $installation_id)"
}

# ---------------------------------------------------------------- Repository

check_visibility() {
    local plan

    step "Repository $REPO ($VISIBILITY, owner: $OWNER_TYPE)"

    if [ "$OWNER_TYPE" = User ]
    then
        plan=$(gh_value user '.plan.name // "unknown"' unknown)

        if [ "$VISIBILITY" = public ]
        then
            log 'Public repository of a personal account: rulesets, environments and Actions are free.'
            log 'Everyone can read it; only you (and your collaborators) can merge.'
        else
            warn "A private repository of a personal account needs GitHub Pro (your plan: $plan) for the"
            warn 'rulesets and the environment this demo uses: on GitHub Free, nothing would block the merge buttons.'
            warn "Its Actions minutes count against your quota (S04 runs a $SLOW_MINUTES-minute job each time it is reset)."
        fi
    else
        plan=$(gh_value "orgs/$OWNER" '.plan.name // "unknown"' unknown)

        if [ "$VISIBILITY" = private ]
        then
            log "Private repository of an organization (plan: $plan). Limitations:"
            log '- the rulesets and the environment need GitHub Team or Enterprise (not GitHub Free);'
            log "- the Actions minutes count against the organization's quota (S04 runs a $SLOW_MINUTES-minute job each time it is reset);"
            log '- installing the App on the organization may need the approval of an organization owner;'
            log "- you need the permission to create repositories in $OWNER."

            if [ "$plan" = free ]
            then
                warn "$OWNER is on GitHub Free: the rulesets cannot be created on a private repository."
            fi
        else
            log 'Public repository of an organization: everyone can read it. The organization may forbid public repositories.'
        fi
    fi

    confirm 'Continue?' y || die 'Stopped.'
}

repo_create() {
    local payload endpoint

    step "Create $REPO"

    if gh api "repos/$REPO" --silent 2>/dev/null
    then
        warn "$REPO already exists."
        confirm 'Set it up anyway (nothing is deleted, what exists is kept or updated)?' n || die 'Stopped: choose another name.'
        REPO_EXISTS=yes

        # An empty repository reports the owner's default for new repositories: keep ours
        if [ "$(gh api "repos/$REPO/branches" --jq length)" -gt 0 ]
        then
            DEFAULT_BRANCH=$(gh api "repos/$REPO" --jq .default_branch)
        fi
    else
        payload=$(jq -n --arg name "${REPO#*/}" --arg description "Fast-forward merge demo: $OPTION_TITLE" --argjson private "$([ "$VISIBILITY" = private ] && printf true || printf false)" \
            '{ name: $name, description: $description, private: $private, has_wiki: false, has_projects: false, auto_init: false }')

        if [ "$OWNER_TYPE" = Organization ]
        then
            endpoint="orgs/$OWNER/repos"
        else
            endpoint='user/repos'
        fi

        gh api "$endpoint" --input - --silent <<< "$payload"
        ok "Created https://github.com/$REPO"
    fi

    # Only "Rebase and merge" (for the features merged into a release branch); greyed out on the default branch
    gh api -X PATCH "repos/$REPO" -F allow_merge_commit=false -F allow_squash_merge=false -F allow_rebase_merge=true \
        -F allow_auto_merge=false -F delete_branch_on_merge=false --silent
    ok 'Merge methods: rebase only; no auto-merge; head branches kept'
}

# render_file <content>: the placeholders of the embedded files
render_file() {
    local content=$1

    content=${content//__OPTION_HOW__/$(option_readme_how)}
    content=${content//__MANUAL__/$(option_readme_manual)}
    content=${content//__SCENARIOS__/$(scenario_table)}
    content=${content//__OPTION_TITLE__/$OPTION_TITLE}
    content=${content//__DEFAULT_BRANCH__/$DEFAULT_BRANCH}
    content=${content//__SCRIPT__/$SCRIPT_NAME}
    content=${content//__REPO__/$REPO}
    printf '%s\n' "$content"
}

# install_files <dir> <path>...: writes embedded files
install_files() {
    local dir=$1 path

    shift

    for path in "$@"
    do
        mkdir -p "$dir/$(dirname "$path")"
        render_file "$(emit_file "$path")" > "$dir/$path"
    done
}

# commit_files <dir> <message> <path>...
commit_files() {
    local dir=$1 message=$2

    shift 2
    install_files "$dir" "$@"
    git -C "$dir" add -- "$@"
    git -C "$dir" commit -q -m "$message"
    log "$message"
}

# files_matching <pattern>: the embedded files whose path matches
files_matching() {
    local path

    for path in $EMBEDDED_FILES
    do
        # shellcheck disable=SC2053
        if [[ $path == $1 ]]
        then
            printf '%s\n' "$path"
        fi
    done
}

# is_unpushed_leftover <dir>: the clone a previous run of create made before its push failed:
# its root commit is the demo script, its origin (if any) is $REPO, its working tree is clean,
# and it has no commits beyond the initial ones (nothing of the user's would be lost)
is_unpushed_leftover() {
    local dir=$1 origin root

    git -C "$dir" rev-parse --is-inside-work-tree > /dev/null 2>&1 || return 1
    [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$dir" && pwd -P)" ] || return 1
    [ -z "$(git -C "$dir" status --porcelain 2>/dev/null)" ] || return 1
    [ "$(git -C "$dir" rev-list --all --count 2>/dev/null)" -le 6 ] || return 1

    root=$(git -C "$dir" rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1)
    [ -n "$root" ] || return 1
    [[ $(git -C "$dir" log -1 --format=%s "$root") == 'chore: add the demo script ('* ]] || return 1

    origin=$(git -C "$dir" remote get-url origin 2>/dev/null || true)

    if [ -n "$origin" ]
    then
        [[ $origin == *[:/]"$REPO".git ]] || return 1
    fi

    # Pushed refs would show as remote-tracking branches
    [ -z "$(git -C "$dir" for-each-ref refs/remotes 2>/dev/null)" ]
}

push_initial_content() {
    local dir=$1 script_path

    step "Initial commits of $DEFAULT_BRANCH"

    if gh api "repos/$REPO/branches/$DEFAULT_BRANCH" --silent 2>/dev/null
    then
        log "$DEFAULT_BRANCH already exists on GitHub: nothing pushed."

        if [ ! -e "$dir" ]
        then
            git clone -q "$(remote_url "$REPO")" "$dir"
            log "Cloned into $dir"
        fi

        return 0
    fi

    if [ -e "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ]
    then
        if is_unpushed_leftover "$dir"
        then
            # Nothing of it reached GitHub: rebuilt from this script, so the content is current
            rm -rf "$dir"
            log "$dir held the unpushed initial commits of a previous run: rebuilt."
        else
            die "$dir exists and is not empty: remove it or pass --dir."
        fi
    fi

    script_path=${BASH_SOURCE[0]}
    [ -f "$script_path" ] || die "Cannot find this script ($script_path) to commit it: run it from a file."

    mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" symbolic-ref HEAD "refs/heads/$DEFAULT_BRANCH"

    cp "$script_path" "$dir/$SCRIPT_NAME"
    chmod +x "$dir/$SCRIPT_NAME"
    git -C "$dir" add -- "$SCRIPT_NAME"
    git -C "$dir" commit -q -m "chore: add the demo script ($OPTION_TITLE)"
    log "chore: add the demo script"

    # shellcheck disable=SC2046
    commit_files "$dir" 'docs: add the README' README.md
    commit_files "$dir" 'ci: add the CI workflow' .github/workflows/ci.yaml
    # shellcheck disable=SC2046
    commit_files "$dir" 'ci: add the tag and release workflows' \
        .github/workflows/workflow-tag-release.yaml .github/workflows/tag-release.yaml .github/workflows/release-followers-stub.yaml \
        $(files_matching '.github/workflows/job-*')
    commit_files "$dir" 'ci: add the fast-forward workflows' \
        .github/scripts/ff-lib.sh .github/workflows/fast-forward-check.yaml .github/workflows/fast-forward.yaml
    commit_files "$dir" 'ci: add the demo scenarios workflow (demo only)' ".github/workflows/$SCENARIO_WORKFLOW"

    git -C "$dir" tag -a 1.0.0 -m 'Release 1.0.0'
    git -C "$dir" remote add origin "$(remote_url "$REPO")"
    git -C "$dir" push -q -u origin "$DEFAULT_BRANCH"
    git -C "$dir" push -q origin 1.0.0
    ok "Pushed $DEFAULT_BRANCH and the tag 1.0.0 (remote $(git -C "$dir" remote get-url origin))"
}

# ruleset_upsert <json>: creates the ruleset, or updates the one with the same name
ruleset_upsert() {
    local name id

    name=$(jq -r .name <<< "$1")
    id=$(gh api "repos/$REPO/rulesets?per_page=100" --jq ".[] | select(.name == \"$name\") | .id" | head -n 1)

    if [ -n "$id" ]
    then
        gh api -X PUT "repos/$REPO/rulesets/$id" --input - --silent <<< "$1"
        ok "Ruleset $name updated"
    else
        gh api -X POST "repos/$REPO/rulesets" --input - --silent <<< "$1"
        ok "Ruleset $name created"
    fi
}

# pull_request_rule <approvals>
pull_request_rule() {
    jq -n --argjson approvals "$1" '{
        type: "pull_request",
        parameters: {
            allowed_merge_methods: [ "merge", "squash", "rebase" ],
            dismiss_stale_reviews_on_push: true,
            require_code_owner_review: false,
            require_last_push_approval: false,
            required_approving_review_count: $approvals,
            required_review_thread_resolution: true
        }
    }'
}

configure_rulesets() {
    local app="{\"actor_id\": $APP_ID, \"actor_type\": \"Integration\", \"bypass_mode\": \"always\"}"

    ruleset_upsert "$(jq -n --arg name "$RULESET_PROTECT" '{
        name: $name, target: "branch", enforcement: "active",
        conditions: { ref_name: { include: [ "~DEFAULT_BRANCH" ], exclude: [] } },
        rules: [ { type: "deletion" }, { type: "non_fast_forward" } ],
        bypass_actors: []
    }')"

    ruleset_upsert "$(jq -n --arg name "$RULESET_FAST_FORWARD" --argjson pr "$(pull_request_rule "$APPROVALS")" --argjson app "$app" '{
        name: $name, target: "branch", enforcement: "active",
        conditions: { ref_name: { include: [ "~DEFAULT_BRANCH" ], exclude: [] } },
        rules: [ { type: "update" }, $pr ],
        bypass_actors: [ $app ]
    }')"

    # Admins (repository role 5) and the App push the release branches of the scenarios directly
    ruleset_upsert "$(jq -n --arg name "$RULESET_RELEASE" --argjson pr "$(pull_request_rule 0)" --argjson app "$app" '{
        name: $name, target: "branch", enforcement: "active",
        conditions: { ref_name: { include: [ "refs/heads/release/*" ], exclude: [] } },
        rules: [ $pr ],
        bypass_actors: [ { actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always" }, $app ]
    }')"
}

configure_repo() {
    step "Configure $REPO"

    gh api -X PUT "repos/$REPO/environments/$ENVIRONMENT" --input - --silent <<< '{ "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true } }'

    if ! grep -qx "$DEFAULT_BRANCH" <<< "$(gh api "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" --jq '.branch_policies[].name')"
    then
        gh api "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" -f name="$DEFAULT_BRANCH" -f type=branch --silent
    fi

    ok "Environment $ENVIRONMENT, usable from $DEFAULT_BRANCH only"

    gh secret set FF_APP_PRIVATE_KEY --repo "$REPO" --env "$ENVIRONMENT" < "$APP_PEM" > /dev/null
    ok "Secret FF_APP_PRIVATE_KEY (environment $ENVIRONMENT)"

    gh variable set FF_APP_ID --repo "$REPO" --body "$APP_ID" > /dev/null
    gh variable set FF_APP_CLIENT_ID --repo "$REPO" --body "$APP_CLIENT_ID" > /dev/null
    gh variable set FF_REQUIRED_APPROVALS --repo "$REPO" --body "$APPROVALS" > /dev/null
    ok "Variables FF_APP_ID=$APP_ID, FF_APP_CLIENT_ID=$APP_CLIENT_ID, FF_REQUIRED_APPROVALS=$APPROVALS"

    configure_actions_policy
    ensure_labels
    configure_rulesets
}

# Since December 2026, GitHub blocks pull_request_target in public repositories unless an Actions
# policy allows it: allow it for the two workflows that need it (the check run, the demo scenarios)
configure_actions_policy() {
    local name='Allow pull_request_target (fast-forward check, demo scenarios)' id policy

    policy=$(jq -n --arg name "$name" '{
        name: $name, enforcement: "active",
        conditions: { workflow_path: { include: [ ".github/workflows/fast-forward-check.yaml", ".github/workflows/demo-scenarios.yaml" ], exclude: [] } },
        rules: [ { type: "restrict_action_events", parameters: { allowed_events: [ "pull_request_target", "workflow_dispatch" ] } } ]
    }')
    id=$(gh_value "repos/$REPO/actions/policies" ".policies[] | select(.name == \"$name\") | .id" '')

    if [ -n "$id" ]
    then
        gh api -X PUT -H 'X-GitHub-Api-Version: 2026-03-10' "repos/$REPO/actions/policies/$id" --input - --silent <<< "$policy" 2>/dev/null && ok "Actions policy updated: $name" && return 0
    else
        gh api -X POST -H 'X-GitHub-Api-Version: 2026-03-10' "repos/$REPO/actions/policies" --input - --silent <<< "$policy" 2>/dev/null && ok "Actions policy created: $name" && return 0
    fi

    warn "Could not create the Actions policy that allows pull_request_target. On a public repository, add it by hand:"
    warn "Settings > Actions > Policies: allow the event pull_request_target for .github/workflows/fast-forward-check.yaml and demo-scenarios.yaml."
}

# ---------------------------------------------------------------- Commands

cmd_create() {
    local arg name='' dir='' approvals='' default_branch='' visibility=''

    while [ $# -gt 0 ]
    do
        arg=$1
        shift

        case $arg in
            --owner) OWNER=${1:?--owner needs a value}; shift ;;
            --name) name=${1:?--name needs a value}; shift ;;
            --public) visibility=public ;;
            --private) visibility=private ;;
            --approvals) approvals=${1:?--approvals needs a value}; shift ;;
            --default-branch) default_branch=${1:?--default-branch needs a value}; shift ;;
            --dir) dir=${1:?--dir needs a value}; shift ;;
            --yes|-y) ASSUME_YES=yes ;;
            -h|--help) usage; return 0 ;;
            -*) die "Unknown option of create: $arg (see ./$SCRIPT_NAME help)" ;;
            */*) OWNER=${arg%%/*}; name=${arg#*/} ;;
            *) name=$arg ;;
        esac
    done

    step 'Tools'
    require_tools git gh jq openssl curl
    require_git_identity
    ok "git, gh, jq, openssl, curl; gh logged in as $(gh api user --jq .login)"

    if [ -z "$OWNER" ]
    then
        ask OWNER 'Owner of the repository (your login, or an organization)' "$(gh api user --jq .login)"
    fi

    OWNER_TYPE=$(gh api "users/$OWNER" --jq .type 2>/dev/null) || die "No user or organization $OWNER on GitHub."

    if [ "$OWNER_TYPE" = User ] && [ "$(gh api user --jq .login)" != "$OWNER" ]
    then
        die "You can only create a repository in your own account or in an organization, not in $OWNER's account."
    fi

    if [ -z "$name" ]
    then
        ask name 'Repository name' "$DEFAULT_REPO_NAME"
    fi

    [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "Invalid repository name: $name"
    REPO="$OWNER/$name"
    require_git_access

    if [ -z "$visibility" ]
    then
        if [ "$OWNER_TYPE" = Organization ]
        then
            visibility=private
        else
            visibility=public
        fi
    fi

    VISIBILITY=$visibility
    DEFAULT_BRANCH=${default_branch:-master}
    APPROVALS=${approvals:-0}
    [[ $APPROVALS =~ ^[0-9]+$ ]] || die "--approvals needs a number, not $APPROVALS"
    dir=${dir:-./$name}
    REPO_EXISTS=no

    check_visibility
    app_setup
    repo_create

    if [ "$REPO_EXISTS" = yes ] && [ -z "$approvals" ]
    then
        APPROVALS=$(gh_value "repos/$REPO/actions/variables/FF_REQUIRED_APPROVALS" .value "$APPROVALS")
    fi

    app_install
    push_initial_content "$dir"
    configure_repo
    run_scenario_workflow

    step 'Done'
    cat >&2 <<EOF
    Repository:   https://github.com/$REPO
    Local clone:  $dir (remote $(remote_url "$REPO"))
    Scenarios:    https://github.com/$REPO/pulls?q=is%3Aopen+label%3Ademo-scenario
    Next:         cd $dir && ./$SCRIPT_NAME status
EOF
}

# parse_repo_option <args>: --repo OWNER/NAME, and --local for scenarios
parse_common_options() {
    OPT_REPO=''
    OPT_LOCAL=no

    while [ $# -gt 0 ]
    do
        case $1 in
            --repo|-R) OPT_REPO=${2:?--repo needs OWNER/NAME}; shift 2 ;;
            --local) OPT_LOCAL=yes; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "Unknown option: $1 (see ./$SCRIPT_NAME help)" ;;
        esac
    done
}

cmd_status() {
    parse_common_options "$@"
    require_tools git gh jq
    resolve_repo "$OPT_REPO"
    DRY_RUN=yes
    step "Scenarios of $REPO ($OPTION_TITLE, $APPROVALS required approval(s))"
    scenarios_run
}

cmd_scenarios() {
    parse_common_options "$@"
    require_tools git gh jq
    resolve_repo "$OPT_REPO"

    if [ "$OPT_LOCAL" = yes ]
    then
        if [ -z "${GITHUB_ACTIONS:-}" ]
        then
            require_git_identity
        fi

        step "Recreate the missing or used scenarios of $REPO ($APPROVALS required approval(s))"
        scenarios_run
    else
        run_scenario_workflow
    fi
}

cmd_set_approvals() {
    local count=${1:-} id ruleset

    [[ $count =~ ^[0-9]+$ ]] || die "Usage: ./$SCRIPT_NAME set-approvals N [--repo OWNER/NAME]"
    shift
    parse_common_options "$@"
    require_tools git gh jq
    resolve_repo "$OPT_REPO"

    step "Required approvals of $REPO: $APPROVALS -> $count"
    gh variable set FF_REQUIRED_APPROVALS --repo "$REPO" --body "$count" > /dev/null
    ok "Variable FF_REQUIRED_APPROVALS=$count (checked by the Fast-forward workflow)"

    id=$(gh api "repos/$REPO/rulesets?per_page=100" --jq ".[] | select(.name == \"$RULESET_FAST_FORWARD\") | .id" | head -n 1)
    [ -n "$id" ] || die "No ruleset $RULESET_FAST_FORWARD in $REPO."
    ruleset=$(gh api "repos/$REPO/rulesets/$id" | jq --argjson count "$count" '{ name, target, enforcement, conditions, bypass_actors,
        rules: [ .rules[] | if .type == "pull_request" then .parameters.required_approving_review_count = $count else . end ] }')
    gh api -X PUT "repos/$REPO/rulesets/$id" --input - --silent <<< "$ruleset"
    ok "Ruleset $RULESET_FAST_FORWARD: $count approval(s) (shown by GitHub in the merge box)"

    APPROVALS=$count
    run_scenario_workflow
}

# run_scenario_workflow: runs the Demo scenarios workflow (with the App token), waits for it, then lists the scenarios
run_scenario_workflow() {
    local start run_id='' attempt

    step "Run the Demo scenarios workflow of $REPO"
    start=$(date -u -v-10S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '10 seconds ago' +%Y-%m-%dT%H:%M:%SZ)

    # Right after the first push, GitHub may not know the workflow yet
    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12
    do
        if gh workflow run "$SCENARIO_WORKFLOW" --repo "$REPO" --ref "$DEFAULT_BRANCH" > /dev/null 2>&1
        then
            break
        fi

        [ "$attempt" -lt 12 ] || die "Cannot run the $SCENARIO_WORKFLOW workflow of $REPO (are Actions enabled?)."
        sleep 5
    done

    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15
    do
        run_id=$(gh run list --repo "$REPO" --workflow "$SCENARIO_WORKFLOW" --event workflow_dispatch --limit 5 \
            --json databaseId,createdAt --jq "[.[] | select(.createdAt >= \"$start\")] | last | .databaseId // empty")

        if [ -n "$run_id" ]
        then
            break
        fi

        sleep 2
    done

    [ -n "$run_id" ] || die "The run of $SCENARIO_WORKFLOW did not show up: see https://github.com/$REPO/actions"
    log "https://github.com/$REPO/actions/runs/$run_id (a few minutes: the workflow waits for some checks)"

    if ! gh run watch "$run_id" --repo "$REPO" --exit-status --interval 10 > /dev/null
    then
        gh run view "$run_id" --repo "$REPO" --log-failed 2>/dev/null | tail -n 30 >&2 || true
        die "The Demo scenarios workflow failed: https://github.com/$REPO/actions/runs/$run_id"
    fi

    ok 'Demo scenarios workflow succeeded'
    DRY_RUN=yes
    step "Scenarios of $REPO"
    scenarios_run
}

main() {
    local command=${1:-}

    if [ $# -gt 0 ]
    then
        shift
    fi

    case $command in
        create) cmd_create "$@" ;;
        status) cmd_status "$@" ;;
        scenarios) cmd_scenarios "$@" ;;
        set-approvals) cmd_set_approvals "$@" ;;
        help|-h|--help) usage ;;
        '') usage; exit 1 ;;
        *) usage >&2; die "Unknown command: $command" ;;
    esac
}

# ================================================================ Scenarios

scenario_slug() {
    case $1 in
        s01) printf 'ready' ;;
        s02) printf 'not-approved' ;;
        s03) printf 'ci-failing' ;;
        s04) printf 'ci-running' ;;
        s05) printf 'behind-default-branch' ;;
        s06) printf 'draft' ;;
        s07) printf 'unresolved-conversation' ;;
        s08) printf 'feature-to-default-branch' ;;
        s09) printf 'feature-into-release' ;;
        s10) printf 'hotfix' ;;
        s11) printf 'stale-head' ;;
        s12) printf 'merge-alias' ;;
        s13) printf 'command-in-text' ;;
        s14) printf 'command-edited' ;;
        s15) printf 'unknown-release' ;;
        s16) printf 'release-without-pr' ;;
    esac
}

scenario_label() {
    printf 'scenario:%s-%s' "$1" "$(scenario_slug "$1")"
}

scenario_upper() {
    printf '%s' "$1" | tr 's' 'S'
}

# release (a pull request release/* -> default branch), feat-master, feat-release, issue, issue-branch
scenario_kind() {
    case $1 in
        s08) printf 'feat-master' ;;
        s09) printf 'feat-release' ;;
        s15) printf 'issue' ;;
        s16) printf 'issue-branch' ;;
        *) printf 'release' ;;
    esac
}

# fresh (up to date with the default branch), behind (one commit behind), hotfix (from the latest tag)
scenario_base() {
    case $1 in
        s05) printf 'behind' ;;
        s10) printf 'hotfix' ;;
        *) printf 'fresh' ;;
    esac
}

scenario_in_option() {
    case " $OPTION_SCENARIOS " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

# S02 only exists when approvals are required
scenario_applies() {
    scenario_in_option "$1" && { [ "$1" != s02 ] || [ "$APPROVALS" -gt 0 ]; }
}

scenario_title() {
    case $1 in
        s01) printf '[S01] Ready: fast-forward release @VERSION@ into @DEFAULT@' ;;
        s02) printf '[S02] Refused, missing approval: release @VERSION@' ;;
        s03) printf '[S03] Refused, CI failing: release @VERSION@' ;;
        s04) printf '[S04] Refused, CI still running: release @VERSION@' ;;
        s05) printf '[S05] Refused, behind @DEFAULT@: release @VERSION@' ;;
        s06) printf '[S06] Refused, draft: release @VERSION@' ;;
        s07) printf '[S07] Refused, unresolved conversation: release @VERSION@' ;;
        s08) printf '[S08] Refused, feature branch targeting @DEFAULT@ directly' ;;
        s09) printf '[S09] Normal merge: feature into release @VERSION@, with GitHub'"'"'s button' ;;
        s10) printf '[S10] Ready: hotfix @VERSION@ from the tag @TAG@' ;;
        s11) printf '[S11] Refused, the head moved since the request: release @VERSION@' ;;
        s12) printf '[S12] Ready, with the /merge alias: release @VERSION@' ;;
        s13) printf '[S13] Ignored, command not on the first line: release @VERSION@' ;;
        s14) printf '[S14] Ignored, command added by editing a comment: release @VERSION@' ;;
        s15) printf '[S15] Refused, Fast-forward run with an unknown or invalid release' ;;
        s16) printf '[S16] Refused, release @VERSION@ has no pull request' ;;
    esac
}

# The part of the description shared by the options (S01 to S10); the options add theirs with option_text
scenario_text() {
    case $1 in
        s01) cat <<'EOF'
### What this covers

The happy path: `@BRANCH@` is up to date with `@DEFAULT@`, the CI is green, nothing is pending.
GitHub shows "Ready to merge" (or the approvals still needed), but its merge buttons stay greyed
out: only the fast-forward can update `@DEFAULT@`.

### What to do

1. Wait for the `ci` check to be green (about 30 seconds after the last push).
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- `@DEFAULT@` moves to the head of `@BRANCH@`: the same commits, with the same SHAs (no merge commit, nothing rewritten).
- GitHub marks this pull request as **Merged**, and the `Fast-forward` check turns green.
- @WHERE_OK@
- The *Tag and Release* workflow tags `@VERSION@`, publishes its GitHub release and closes the milestone `@VERSION@`.
- The *Demo scenarios* workflow creates a new S01, and rebases the other scenarios onto the new `@DEFAULT@`.
EOF
        ;;
        s02) cat <<'EOF'
### What this covers

@APPROVALS@ approval(s) are required (variable `FF_REQUIRED_APPROVALS`, and the ruleset of
`@DEFAULT@`), and nobody approved this pull request. Everything else is ready.

### What to do

1. Wait for the `ci` check to be green.
1. Do **not** approve. @TRIGGER@

### Expected result

- Refused: "@APPROVALS@ approval(s) required, 0 found." @WHERE_REFUSED@
- Then approve, and @RETRY@: fast-forwarded, as in S01.
- If you approve without merging, `./@SCRIPT@ scenarios` pushes an empty commit to this branch, which dismisses the approval.
EOF
        ;;
        s03) cat <<'EOF'
### What this covers

The CI gate: this release adds a file named `FAIL`, which makes the `ci` check fail.

### What to do

1. Wait for the `ci` check to fail (about 30 seconds after the last push).
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- Refused: "CI not green: test (completed failure)." @WHERE_REFUSED@
- To see it pass: remove `FAIL` on this branch, wait for the green CI, and @RETRY@ (then `./@SCRIPT@ scenarios` recreates S03).
EOF
        ;;
        s04) cat <<'EOF'
### What this covers

A CI that has not finished: this release adds a file named `SLOW`, which makes the `ci` check
run for @SLOW@ minutes after each push.

### What to do

1. While the `ci` check is still running (yellow, @SLOW@ minutes after the last push):
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- Refused: "CI not green: test (in_progress)." @WHERE_REFUSED@
- After @SLOW@ minutes, the CI is green and this is a ready release, as in S01.
- `./@SCRIPT@ scenarios` pushes an empty commit to restart the slow CI once it has finished.
EOF
        ;;
        s05) cat <<'EOF'
### What this covers

`@BRANCH@` was created from the parent of `@DEFAULT@`: `@DEFAULT@` has a commit that the release
lacks, so moving `@DEFAULT@` to the release would drop that commit. A fast-forward is impossible.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- Refused: "`@DEFAULT@` has commits that `@BRANCH@` lacks (diverged): rebase `@BRANCH@` onto `@DEFAULT@` and push." @WHERE_REFUSED@
- To merge it for real: rebase `@BRANCH@` onto `@DEFAULT@` and force-push, then @RETRY@. The commits are rewritten by the person who rebases, before the review, never by the merge (then `./@SCRIPT@ scenarios` recreates S05).
EOF
        ;;
        s06) cat <<'EOF'
### What this covers

A draft pull request is never fast-forwarded.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- Refused: "The pull request is a draft: mark it ready for review first." @WHERE_REFUSED@
- Then click "Ready for review", and @RETRY@: fast-forwarded, as in S01.
- If you mark it ready without merging, `./@SCRIPT@ scenarios` turns it back into a draft.
EOF
        ;;
        s07) cat <<'EOF'
### What this covers

An unresolved review conversation (the ruleset requires them all resolved): the App opened one
on `releases/@VERSION@.md`. GitHub's merge box says so too.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. Do **not** resolve the conversation. @TRIGGER@

### Expected result

- Refused: "1 review thread(s) unresolved." @WHERE_REFUSED@
- Then resolve the conversation, and @RETRY@: fast-forwarded, as in S01.
- If you resolve it without merging, `./@SCRIPT@ scenarios` opens a new conversation.
EOF
        ;;
        s08) cat <<'EOF'
### What this covers

Only a `release/*` branch can reach `@DEFAULT@`: `@BRANCH@` targets `@DEFAULT@` directly.

### What to do

1. Look at the checks and at the merge box.
1. @S08_STEP@

### Expected result

- The `Fast-forward` check fails: "Only a release/* branch can be merged into @DEFAULT@", and says how to fix it.
- GitHub's merge buttons are greyed out.
- @S08_RESULT@
- The fix: retarget this pull request to a release branch (then `./@SCRIPT@ scenarios` recreates S08).
EOF
        ;;
        s09) cat <<'EOF'
### What this covers

The day-to-day flow: a feature is merged into the release branch `@BASE_BRANCH@` with GitHub's own
button. The fast-forward is only for `release/*` -> `@DEFAULT@`.

### What to do

1. Wait for the `ci` check to be green.
1. Click **Rebase and merge** (the only merge method enabled in this repository).

### Expected result

- Merged into `@BASE_BRANCH@` by GitHub. There is no `Fast-forward` check on this pull request.
- @S09_RESULT@
- The *Demo scenarios* workflow creates a new S09.
EOF
        ;;
        s10) cat <<'EOF'
### What this covers

A hotfix: `@BRANCH@` was created from the latest tag `@TAG@` (patch version + 1), and goes
through the same fast-forward as a release.

### What to do

1. Wait for the `ci` check to be green.
1. @APPROVE_STEP@
1. @TRIGGER@

### Expected result

- As in S01: `@DEFAULT@` moves to the head of `@BRANCH@`, this pull request is **Merged**, and the tag `@VERSION@` is created. @WHERE_OK@
- If `@DEFAULT@` moved past `@TAG@` (another release merged since), it is refused as in S05; `./@SCRIPT@ scenarios` then recreates S10 from the new latest tag.
EOF
        ;;
        *) option_text "$1" ;;
    esac
}

# A row per scenario of the option, for the README
scenario_table() {
    local id

    printf '| Scenario | Label | What it shows |\n|---|---|---|\n'

    for id in $OPTION_SCENARIOS
    do
        printf '| %s | `%s` | %s |\n' "$(scenario_upper "$id")" "$(scenario_label "$id")" \
            "$(scenario_title "$id" | sed -e 's/^\[S[0-9]*\] //' -e 's/@VERSION@/X.Y.Z/g' -e 's/@DEFAULT@/__DEFAULT_BRANCH__/g' -e 's/the tag @TAG@/the latest tag/g')"
    done

    printf '\nS02 only exists when approvals are required (`./%s set-approvals N`, N > 0).\n' "$SCRIPT_NAME"
}

# render <text>: replaces the @PLACEHOLDERS@ with the S_* values of the current scenario
render() {
    local t=$1 approve

    if [ "$APPROVALS" -gt 0 ]
    then
        approve='Approve this pull request (@APPROVALS@ approval(s) required; its author is the App, so you can).'
    else
        approve='No approval needed: 0 are required (`./@SCRIPT@ set-approvals N` to change it).'
    fi

    t=${t//@TRIGGER@/$(option_trigger)}
    t=${t//@WHERE_OK@/$(option_where_ok)}
    t=${t//@WHERE_REFUSED@/$(option_where_refused)}
    t=${t//@RETRY@/$(option_retry)}
    t=${t//@S08_STEP@/$(option_s08_step)}
    t=${t//@S08_RESULT@/$(option_s08_result)}
    t=${t//@S09_RESULT@/$(option_s09_result)}
    t=${t//@APPROVE_STEP@/$approve}
    t=${t//@APPROVALS@/$APPROVALS}
    t=${t//@IDU@/$(scenario_upper "$S_ID")}
    t=${t//@ID@/$S_ID}
    t=${t//@VERSION@/$S_VERSION}
    t=${t//@BRANCH@/$S_BRANCH}
    t=${t//@BASE_BRANCH@/$S_BASE_BRANCH}
    t=${t//@BASE_DESC@/$S_BASE_DESC}
    t=${t//@TAG@/$S_TAG}
    t=${t//@HEAD@/${S_HEAD:0:7}}
    t=${t//@PARENT@/${S_PARENT:0:7}}
    t=${t//@DEFAULT@/$DEFAULT_BRANCH}
    t=${t//@SCRIPT@/$SCRIPT_NAME}
    t=${t//@SLOW@/$SLOW_MINUTES}
    t=${t//@OPTION_TITLE@/$OPTION_TITLE}
    printf '%s' "$t"
}

scenario_body() {
    local setup

    case $(scenario_kind "$S_ID") in
        issue) setup='- No branch: the release does not exist.' ;;
        feat-release) setup='- `@BRANCH@`, created from the release branch `@BASE_BRANCH@` (itself created from `@DEFAULT@`), with 1 commit.' ;;
        feat-master) setup='- `@BRANCH@`, created from `@DEFAULT@`, with 1 commit.' ;;
        *) setup='- `@BRANCH@`, created from @BASE_DESC@.' ;;
    esac

    setup+=$'\n''- Required approvals: @APPROVALS@ (`./@SCRIPT@ set-approvals N` to change it).'

    render "<!-- demo-scenario: @ID@ -->
> [!NOTE]
> **Demo scenario @IDU@** of @OPTION_TITLE@. It is not part of the release flow: \`@SCRIPT@\` created it,
> and the *Demo scenarios* workflow recreates it once it has been used. \`./@SCRIPT@ status\` lists
> the scenarios, \`./@SCRIPT@ scenarios\` recreates the missing or used ones.

$(scenario_text "$S_ID")

### Setup

$setup
"
}

# ---------------------------------------------------------------- Scenario state

# need <what>: records a fix of the current scenario; in a dry run (status), returns 1 so that it is not made
need() {
    S_TODO+="${S_TODO:+; }$1"

    if [ "$DRY_RUN" = yes ]
    then
        return 1
    fi

    log "$(scenario_upper "$S_ID"): $1"
}

ensure_labels() {
    local id

    gh label create demo-scenario --repo "$REPO" --color 5319e7 --description 'Demo scenario (not part of the release flow)' --force > /dev/null

    for id in $OPTION_SCENARIOS
    do
        gh label create "$(scenario_label "$id")" --repo "$REPO" --color c5def5 \
            --description "$(scenario_title "$id" | sed -e 's/^\[S[0-9]*\] //' -e 's/@VERSION@/X.Y.Z/g' -e "s/@DEFAULT@/$DEFAULT_BRANCH/g" -e 's/the tag @TAG@/the latest tag/g' | cut -c 1-100)" \
            --force > /dev/null
    done

    ok "Labels demo-scenario and scenario:*"
}

# work_init: a temporary clone, to create the branches of the scenarios
work_init() {
    local slug id

    if [ -n "$WORK" ]
    then
        return 0
    fi

    require_git_access
    WORK_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/ff-demo.XXXXXX")
    trap 'rm -rf "$WORK_ROOT"' EXIT
    WORK=$WORK_ROOT/repo
    git clone -q "$(remote_url "$REPO")" "$WORK"

    # In the Demo scenarios workflow: the commits are the App's
    if [ -n "${GITHUB_ACTIONS:-}" ] && [ -n "${FF_APP_SLUG:-}" ]
    then
        slug="${FF_APP_SLUG}[bot]"
        id=$(gh api "users/$slug" --jq .id)
        git -C "$WORK" config user.name "$slug"
        git -C "$WORK" config user.email "$id+$slug@users.noreply.github.com"
    fi
}

g() {
    git -C "$WORK" "$@"
}

g_fetch() {
    g fetch -q --prune --tags --force origin '+refs/heads/*:refs/remotes/origin/*'
}

# versions: the X.Y.Z of every release branch and tag
versions() {
    g ls-remote --heads --tags origin | sed -n -E 's#.*refs/(heads/release/|tags/)([0-9]+\.[0-9]+\.[0-9]+)$#\2#p' | sort -u
}

# next_version: NEXT_VERSION, the minor after the highest version
next_version() {
    local major=1 minor=0 v v_major v_minor rest

    for v in $(versions)
    do
        v_major=${v%%.*}
        rest=${v#*.}
        v_minor=${rest%%.*}

        if [ "$v_major" -gt "$major" ] || { [ "$v_major" -eq "$major" ] && [ "$v_minor" -gt "$minor" ]; }
        then
            major=$v_major
            minor=$v_minor
        fi
    done

    NEXT_VERSION="$major.$((minor + 1)).0"
}

latest_tag() {
    gh api "repos/$REPO/tags?per_page=100" --jq '.[].name' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 || true
}

# patch_after <X.Y.Z>
patch_after() {
    printf '%s.%s' "${1%.*}" "$(( ${1##*.} + 1 ))"
}

# compare_status <sha>: ahead, behind, diverged or identical, of the sha against the default branch
compare_status() {
    gh api "repos/$REPO/compare/$DEFAULT_BRANCH...$1" --jq .status
}

branch_exists() {
    gh api "repos/$REPO/git/ref/heads/$1" --silent 2>/dev/null
}

delete_branch() {
    gh api -X DELETE "repos/$REPO/git/refs/heads/$1" --silent 2>/dev/null || true
}

ensure_milestone() {
    if ! grep -qxF "$1" <<< "$(gh api "repos/$REPO/milestones?state=all&per_page=100" --jq '.[].title')"
    then
        gh api "repos/$REPO/milestones" -f title="$1" -f description="Demo release $1" --silent
    fi
}

# write_and_commit <path> <content> <message>
write_and_commit() {
    mkdir -p "$WORK/$(dirname "$1")"
    printf '%s\n' "$2" > "$WORK/$1"
    g add -- "$1"
    g commit -q -m "$3"
}

# push_branch <branch>: pushes the local branch "scenario" (forced: the branches belong to the scenarios)
push_branch() {
    local output

    if ! output=$(g push -q --force origin "scenario:refs/heads/$1" 2>&1)
    then
        printf '%s\n' "$output" >&2
        return 1
    fi
}

# quiet <command>...: runs the command, shows its stderr only when it fails (gh prints hints)
quiet() {
    local error status=0

    error=$(mktemp "${TMPDIR:-/tmp}/ff-demo-err.XXXXXX")
    "$@" 2> "$error" || status=$?

    if [ "$status" -ne 0 ]
    then
        cat "$error" >&2
    fi

    rm -f "$error"
    return "$status"
}

# body_file: the description of the current scenario, in a temporary file
body_file() {
    local file

    file=$(mktemp "${TMPDIR:-/tmp}/ff-demo-body.XXXXXX")
    scenario_body > "$file"
    printf '%s' "$file"
}

# pr_create <head> <base> [draft yes|no] [milestone]: S_NUMBER, S_URL
pr_create() {
    local file title args

    file=$(body_file)
    title=$(render "$(scenario_title "$S_ID")")
    args=(--repo "$REPO" --head "$1" --base "$2" --title "$title" --body-file "$file" --label demo-scenario --label "$(scenario_label "$S_ID")")

    if [ "${3:-no}" = yes ]
    then
        args+=(--draft)
    fi

    if [ -n "${4:-}" ]
    then
        args+=(--milestone "$4")
    fi

    S_URL=$(quiet gh pr create "${args[@]}")
    S_NUMBER=${S_URL##*/}
    rm -f "$file"
}

# pr_sync_text <number> <title> <body>: updates the title and the description when they changed
pr_sync_text() {
    local title body file

    title=$(render "$(scenario_title "$S_ID")")
    body=$(scenario_body)

    if [ "$title" != "$2" ] || [ "$(printf '%s' "$body" | tr -d '\r')" != "$(printf '%s' "$3" | tr -d '\r')" ]
    then
        if need 'update the title and the description'
        then
            file=$(mktemp "${TMPDIR:-/tmp}/ff-demo-body.XXXXXX")
            printf '%s' "$body" > "$file"
            quiet gh pr edit "$1" --repo "$REPO" --title "$title" --body-file "$file" > /dev/null
            rm -f "$file"
        fi
    fi
}

# close_pr <number> <reason> [branch to delete]
close_pr() {
    quiet gh pr close "$1" --repo "$REPO" --comment "Demo: closed by \`$SCRIPT_NAME\` ($2). A new $(scenario_upper "$S_ID") replaces it." > /dev/null

    if [ -n "${3:-}" ]
    then
        delete_branch "$3"
    fi
}

# release_commits <version>: the commits of a release branch of the current scenario
release_commits() {
    local upper

    upper=$(scenario_upper "$S_ID")
    write_and_commit "releases/$1.md" "# Release $1

Demo scenario $upper ($(scenario_slug "$S_ID")): the notes of the release $1." "docs($S_ID): add the notes of release $1"
    write_and_commit "features/$1.txt" "The feature of the release $1 (demo scenario $upper)." "feat($S_ID): add the feature of release $1"

    case $S_ID in
        s03) write_and_commit FAIL 'Demo scenario S03: this file makes the CI fail. Remove it to make the CI pass.' "test($S_ID): make the CI fail" ;;
        s04) write_and_commit SLOW "$SLOW_MINUTES" "test($S_ID): make the CI run for $SLOW_MINUTES minutes" ;;
    esac
}

# set_release_vars <branch> <head sha>: S_VERSION, S_BRANCH, S_HEAD, S_PARENT, S_TAG, S_BASE_DESC
set_release_vars() {
    S_BRANCH=$1
    S_VERSION=${1#release/}
    S_HEAD=$2
    S_PARENT=$(gh api "repos/$REPO/commits/$2" --jq '.parents[0].sha')

    case $(scenario_base "$S_ID") in
        behind) S_BASE_DESC="the parent of \`$DEFAULT_BRANCH\` (\`$DEFAULT_BRANCH~1\`)" ;;
        hotfix)
            S_TAG="${S_VERSION%.*}.$(( ${S_VERSION##*.} - 1 ))"
            S_BASE_DESC="the tag \`$S_TAG\`"
        ;;
        *) S_BASE_DESC="\`$DEFAULT_BRANCH\`" ;;
    esac
}

create_release() {
    local base tag='' version

    work_init
    g_fetch

    case $(scenario_base "$S_ID") in
        behind)
            next_version
            version=$NEXT_VERSION
            base="origin/$DEFAULT_BRANCH~1"
        ;;
        hotfix)
            tag=$(latest_tag)

            if [ -z "$tag" ]
            then
                warn 'No X.Y.Z tag: S10 cannot be created.'
                return 0
            fi

            version=$(patch_after "$tag")

            while branch_exists "release/$version"
            do
                version=$(patch_after "$version")
            done

            base="refs/tags/$tag^{commit}"
        ;;
        *)
            next_version
            version=$NEXT_VERSION
            base="origin/$DEFAULT_BRANCH"
        ;;
    esac

    g checkout -q -B scenario "$base"
    release_commits "$version"
    push_branch "release/$version"
    ensure_milestone "$version"
    set_release_vars "release/$version" "$(g rev-parse HEAD)"
    pr_create "$S_BRANCH" "$DEFAULT_BRANCH" "$([ "$S_ID" = s06 ] && printf yes || printf no)" "$version"
    release_created_hook
}

# release_created_hook: what a new release scenario needs once its pull request exists
release_created_hook() {
    case $S_ID in
        s07) add_conversation "$S_NUMBER" "$S_HEAD" "releases/$S_VERSION.md" ;;
        s11) option_make_stale "$S_NUMBER" "$S_HEAD" "$S_PARENT" ;;
    esac
}

# refresh_release <branch>: rebases the branch onto the default branch
refresh_release() {
    work_init
    g_fetch
    g checkout -q -B scenario "origin/$1"

    if ! g rebase -q "origin/$DEFAULT_BRANCH" > /dev/null 2>&1
    then
        g rebase --abort > /dev/null 2>&1 || true
        return 1
    fi

    push_branch "$1"
    S_HEAD=$(g rev-parse HEAD)
    S_PARENT=$(g rev-parse HEAD~1)
}

# push_commit <branch> <message> [file content]: an empty commit, or a commit that writes a file
push_commit() {
    work_init
    g_fetch
    g checkout -q -B scenario "origin/$1"

    if [ -n "${3:-}" ]
    then
        write_and_commit "$3" "$4" "$2"
    else
        g commit -q --allow-empty -m "$2"
    fi

    push_branch "$1"
    S_HEAD=$(g rev-parse HEAD)
    S_PARENT=$(g rev-parse HEAD~1)
}

add_conversation() {
    jq -n --arg sha "$2" --arg path "$3" '{
        commit_id: $sha,
        event: "COMMENT",
        body: "Demo scenario S07: a conversation to resolve before the fast-forward.",
        comments: [ { path: $path, line: 1, side: "RIGHT", body: "Is this title right? (Demo scenario S07: resolve this conversation to unblock the fast-forward.)" } ]
    }' | gh api "repos/$REPO/pulls/$1/reviews" --input - --silent
}

# pr_reviews <number>: approvals (latest review of each person) and unresolved threads, as "approvals unresolved"
pr_reviews() {
    gh api graphql -F owner="$OWNER" -F name="${REPO#*/}" -F number="$1" -f query='
        query($owner: String!, $name: String!, $number: Int!) {
            repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                    latestOpinionatedReviews(first: 100) { nodes { state } }
                    reviewThreads(first: 100) { nodes { isResolved } }
                }
            }
        }' --jq '.data.repository.pullRequest | "\([.latestOpinionatedReviews.nodes[] | select(.state == "APPROVED")] | length) \([.reviewThreads.nodes[] | select(.isResolved | not)] | length)"'
}

# find_prs <label>: the open pull requests of the label, oldest first (JSON)
find_prs() {
    gh pr list --repo "$REPO" --state open --label "$1" --limit 20 \
        --json number,url,headRefName,headRefOid,baseRefName,isDraft,title,body --jq 'sort_by(.number)'
}

# close_duplicates <json>: keeps the oldest
close_duplicates() {
    local number

    for number in $(jq -r '.[1:][].number' <<< "$1")
    do
        if need "close the duplicate #$number"
        then
            quiet gh pr close "$number" --repo "$REPO" --comment 'Demo: duplicate scenario, closed.' > /dev/null
        fi
    done
}

ensure_release() {
    local prs number head sha base draft title body relation tag expected reviews

    prs=$(find_prs "$(scenario_label "$S_ID")")

    if [ "$(jq length <<< "$prs")" -eq 0 ]
    then
        need 'create it' && create_release
        return 0
    fi

    close_duplicates "$prs"
    number=$(jq -r '.[0].number' <<< "$prs")
    S_NUMBER=$number
    S_URL=$(jq -r '.[0].url' <<< "$prs")
    head=$(jq -r '.[0].headRefName' <<< "$prs")
    sha=$(jq -r '.[0].headRefOid' <<< "$prs")
    base=$(jq -r '.[0].baseRefName' <<< "$prs")
    draft=$(jq -r '.[0].isDraft' <<< "$prs")
    title=$(jq -r '.[0].title' <<< "$prs")
    body=$(jq -r '.[0].body' <<< "$prs")

    if [[ ! $head =~ ^release/[0-9]+\.[0-9]+\.[0-9]+$ ]]
    then
        need "recreate it (its branch $head is not a release branch)" && { close_pr "$number" "not a release branch"; create_release; }
        return 0
    fi

    set_release_vars "$head" "$sha"

    if [ "$base" != "$DEFAULT_BRANCH" ] && need "retarget it to $DEFAULT_BRANCH (it targets $base)"
    then
        quiet gh pr edit "$number" --repo "$REPO" --base "$DEFAULT_BRANCH" > /dev/null
    fi

    relation=$(compare_status "$sha")

    case $(scenario_base "$S_ID") in
        behind)
            if [ "$relation" = ahead ]
            then
                need "recreate it (it is not behind $DEFAULT_BRANCH anymore)" && { close_pr "$number" "not behind $DEFAULT_BRANCH anymore" "$head"; create_release; }
                return 0
            fi
        ;;
        hotfix)
            tag=$(latest_tag)
            expected=$(patch_after "${tag:-0.0.0}")

            if [ "$S_VERSION" != "$expected" ] || [ "$relation" != ahead ]
            then
                need "recreate it from the latest tag $tag (it is $S_VERSION, $relation)" && { close_pr "$number" "a newer tag, $tag, exists" "$head"; create_release; }
                return 0
            fi
        ;;
        *)
            if [ "$relation" != ahead ] && need "rebase it onto $DEFAULT_BRANCH (it is $relation)"
            then
                if ! refresh_release "$head"
                then
                    log "The rebase failed: recreating $(scenario_upper "$S_ID")."
                    close_pr "$number" "it could not be rebased onto $DEFAULT_BRANCH" "$head"
                    create_release
                    return 0
                fi
            fi
        ;;
    esac

    if [ "$S_ID" = s06 ] && [ "$draft" != true ] && need 'turn it back into a draft'
    then
        quiet gh pr ready "$number" --repo "$REPO" --undo > /dev/null
    elif [ "$S_ID" != s06 ] && [ "$draft" = true ] && need 'mark it ready for review'
    then
        quiet gh pr ready "$number" --repo "$REPO" > /dev/null
    fi

    reviews=$(pr_reviews "$number")

    case $S_ID in
        s02)
            if [ "${reviews% *}" -gt 0 ] && need 'dismiss the approval (empty commit)'
            then
                push_commit "$head" "chore($S_ID): dismiss the approval of the demo scenario"
            fi
        ;;
        s03)
            if ! gh api "repos/$REPO/contents/FAIL?ref=$head" --silent 2>/dev/null && need 'add the FAIL file again'
            then
                push_commit "$head" "test($S_ID): make the CI fail" FAIL 'Demo scenario S03: this file makes the CI fail. Remove it to make the CI pass.'
            fi
        ;;
        s04)
            if [ "$(gh api "repos/$REPO/commits/$S_HEAD/check-runs?check_name=test" --jq '.check_runs[0].status // "none"')" = completed ] \
                && need 'restart the slow CI (empty commit)'
            then
                push_commit "$head" "test($S_ID): restart the slow CI"
            fi
        ;;
        s07)
            if [ "${reviews#* }" -eq 0 ] && need 'open a new review conversation'
            then
                add_conversation "$number" "$S_HEAD" "releases/$S_VERSION.md"
            fi
        ;;
        s11)
            option_ensure_stale "$number"
        ;;
    esac

    pr_sync_text "$number" "$title" "$body"
}

ensure_feat_master() {
    local prs number base

    S_BRANCH="feat/s08-$(scenario_slug s08)"
    prs=$(find_prs "$(scenario_label "$S_ID")")

    if [ "$(jq length <<< "$prs")" -eq 0 ]
    then
        if need 'create it'
        then
            work_init
            g_fetch
            g checkout -q -B scenario "origin/$DEFAULT_BRANCH"
            write_and_commit "features/s08-$(date -u +%Y%m%d%H%M%S).txt" 'A feature that targets the default branch directly (demo scenario S08).' \
                "feat($S_ID): add a feature that targets $DEFAULT_BRANCH directly"
            push_branch "$S_BRANCH"
            pr_create "$S_BRANCH" "$DEFAULT_BRANCH"
        fi

        return 0
    fi

    close_duplicates "$prs"
    number=$(jq -r '.[0].number' <<< "$prs")
    S_NUMBER=$number
    S_URL=$(jq -r '.[0].url' <<< "$prs")
    S_BRANCH=$(jq -r '.[0].headRefName' <<< "$prs")
    base=$(jq -r '.[0].baseRefName' <<< "$prs")

    if [ "$base" != "$DEFAULT_BRANCH" ] && need "retarget it to $DEFAULT_BRANCH (it targets $base)"
    then
        quiet gh pr edit "$number" --repo "$REPO" --base "$DEFAULT_BRANCH" > /dev/null
    fi

    pr_sync_text "$number" "$(jq -r '.[0].title' <<< "$prs")" "$(jq -r '.[0].body' <<< "$prs")"
}

ensure_feat_release() {
    local prs number base

    prs=$(find_prs "$(scenario_label "$S_ID")")

    if [ "$(jq length <<< "$prs")" -gt 0 ]
    then
        close_duplicates "$prs"
        number=$(jq -r '.[0].number' <<< "$prs")
        S_NUMBER=$number
        S_URL=$(jq -r '.[0].url' <<< "$prs")
        S_BRANCH=$(jq -r '.[0].headRefName' <<< "$prs")
        base=$(jq -r '.[0].baseRefName' <<< "$prs")
        S_BASE_BRANCH=$base
        S_VERSION=${base#release/}

        if [[ $base == release/* ]]
        then
            pr_sync_text "$number" "$(jq -r '.[0].title' <<< "$prs")" "$(jq -r '.[0].body' <<< "$prs")"
            return 0
        fi

        need "recreate it (it targets $base, not a release branch)" || return 0
        close_pr "$number" "it targets $base" "$S_BRANCH"
    else
        need 'create it' || return 0
    fi

    work_init
    g_fetch
    next_version
    S_VERSION=$NEXT_VERSION
    S_BASE_BRANCH="release/$S_VERSION"
    S_BRANCH="feat/s09-into-release-$S_VERSION"
    g checkout -q -B scenario "origin/$DEFAULT_BRANCH"
    write_and_commit "releases/$S_VERSION.md" "# Release $S_VERSION

Demo scenario S09: the release that receives a feature." "docs($S_ID): add the notes of release $S_VERSION"
    push_branch "$S_BASE_BRANCH"
    write_and_commit "features/$S_VERSION-s09.txt" "A feature of the release $S_VERSION (demo scenario S09)." "feat($S_ID): add a feature to release $S_VERSION"
    push_branch "$S_BRANCH"
    pr_create "$S_BRANCH" "$S_BASE_BRANCH"
}

# find_issues <label>: the open issues of the label, oldest first (JSON)
find_issues() {
    gh issue list --repo "$REPO" --state open --label "$1" --limit 20 --json number,url,title,body --jq 'sort_by(.number)'
}

# issue_create: S_NUMBER, S_URL
issue_create() {
    local file

    file=$(body_file)
    S_URL=$(quiet gh issue create --repo "$REPO" --title "$(render "$(scenario_title "$S_ID")")" --body-file "$file" --label demo-scenario --label "$(scenario_label "$S_ID")")
    S_NUMBER=${S_URL##*/}
    rm -f "$file"
}

issue_sync_text() {
    local title body file

    title=$(render "$(scenario_title "$S_ID")")
    body=$(scenario_body)

    if [ "$title" != "$2" ] || [ "$(printf '%s' "$body" | tr -d '\r')" != "$(printf '%s' "$3" | tr -d '\r')" ]
    then
        if need 'update the title and the description'
        then
            file=$(mktemp "${TMPDIR:-/tmp}/ff-demo-body.XXXXXX")
            printf '%s' "$body" > "$file"
            quiet gh issue edit "$1" --repo "$REPO" --title "$title" --body-file "$file" > /dev/null
            rm -f "$file"
        fi
    fi
}

ensure_issue() {
    local issues number body branch

    issues=$(find_issues "$(scenario_label "$S_ID")")
    S_VERSION='9.9.9'
    S_BRANCH='release/9.9.9'
    S_BASE_DESC="\`$DEFAULT_BRANCH\`, without any pull request"

    if [ "$(jq length <<< "$issues")" -gt 0 ]
    then
        number=$(jq -r '.[0].number' <<< "$issues")
        S_NUMBER=$number
        S_URL=$(jq -r '.[0].url' <<< "$issues")
        body=$(jq -r '.[0].body' <<< "$issues")

        if [ "$(scenario_kind "$S_ID")" = issue ]
        then
            issue_sync_text "$number" "$(jq -r '.[0].title' <<< "$issues")" "$body"
            return 0
        fi

        # issue-branch: the branch must exist, without any pull request
        branch=$(sed -n -E 's/.*`(release\/[0-9]+\.[0-9]+\.[0-9]+)`.*/\1/p' <<< "$body" | head -n 1)

        if [ -n "$branch" ] && branch_exists "$branch" \
            && [ "$(gh pr list --repo "$REPO" --head "$branch" --state all --json number --jq length)" -eq 0 ]
        then
            S_BRANCH=$branch
            S_VERSION=${branch#release/}
            issue_sync_text "$number" "$(jq -r '.[0].title' <<< "$issues")" "$body"
            return 0
        fi

        need "recreate it (${branch:-its branch} is gone or has a pull request)" || return 0
        quiet gh issue close "$number" --repo "$REPO" --comment "Demo: closed by \`$SCRIPT_NAME\`: ${branch:-the branch} is gone or has a pull request. A new $(scenario_upper "$S_ID") replaces it." > /dev/null
    else
        need 'create it' || return 0
    fi

    if [ "$(scenario_kind "$S_ID")" = issue-branch ]
    then
        work_init
        g_fetch
        next_version
        S_VERSION=$NEXT_VERSION
        S_BRANCH="release/$S_VERSION"
        g checkout -q -B scenario "origin/$DEFAULT_BRANCH"
        release_commits "$S_VERSION"
        push_branch "$S_BRANCH"
    fi

    issue_create
}

# close_inapplicable <id>: closes what is left of a scenario that does not apply anymore (S02 at 0 approvals)
close_inapplicable() {
    local number

    for number in $(find_prs "$(scenario_label "$S_ID")" | jq -r '.[].number')
    do
        if need "close #$number (it does not apply: $APPROVALS required approvals)"
        then
            quiet gh pr close "$number" --repo "$REPO" --comment "Demo: closed by \`$SCRIPT_NAME\`: this scenario does not apply with $APPROVALS required approval(s)." > /dev/null
        fi
    done
}

# scenarios_run: checks every scenario of the option; fixes it unless DRY_RUN=yes; prints a table
scenarios_run() {
    local id kind state summary='' missing=0

    if [ "$DRY_RUN" != yes ]
    then
        ensure_labels
    fi

    for id in $ALL_SCENARIOS
    do
        scenario_in_option "$id" || continue
        S_ID=$id S_TODO='' S_NUMBER='' S_URL='' S_VERSION='' S_BRANCH='' S_BASE_BRANCH='' S_BASE_DESC='' S_TAG='' S_HEAD='' S_PARENT=''

        if ! scenario_applies "$id"
        then
            close_inapplicable
            state="does not apply ($APPROVALS required approvals)"
        else
            kind=$(scenario_kind "$id")

            case $kind in
                release) ensure_release ;;
                feat-master) ensure_feat_master ;;
                feat-release) ensure_feat_release ;;
                issue|issue-branch) ensure_issue ;;
            esac

            if [ -z "$S_TODO" ]
            then
                state="${C_GREEN}ok${C_OFF}"
            elif [ "$DRY_RUN" = yes ]
            then
                state="${C_YELLOW}to fix:${C_OFF} $S_TODO"
                missing=$((missing + 1))
            else
                state="${C_GREEN}fixed:${C_OFF} $S_TODO"
            fi
        fi

        summary+=$(printf '%s%-4s%s %-26s %-6s %s' "$C_BOLD" "$(scenario_upper "$id")" "$C_OFF" "$(scenario_slug "$id")" "${S_NUMBER:+#$S_NUMBER}" "$state")$'\n'

        if [ -n "$S_URL" ]
        then
            summary+="                                    $S_URL"$'\n'
        fi
    done

    printf '%s' "$summary"

    if [ "$DRY_RUN" = yes ] && [ "$missing" -gt 0 ]
    then
        printf '\n%s scenario(s) to fix: run ./%s scenarios\n' "$missing" "$SCRIPT_NAME"
    fi
}
