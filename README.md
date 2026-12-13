# Fast-forward merge demos

Three self-contained scripts, one per way of triggering the fast-forward merge of a release
branch into the default branch (linear history, commits never rewritten, GitHub's merge buttons
greyed out):

| Script | Option | How a release is merged |
|---|---|---|
| `ff-comment.sh` | 1 | Comment `/fast-forward` (or `/merge`) on the pull request |
| `ff-checkbox.sh` | 2 | Tick "Fast-forward now" in the App's comment (the solution of this repository) |
| `ff-dispatch.sh` | 3 | Actions > Fast-forward > Run workflow, with the release version |

Each script creates a demo repository (it is its first commit), with the workflows, the rulesets,
the GitHub App settings, and every scenario as a pull request (or an issue) that says what to do
and what to expect:

```sh
GITHUB_HOST=github.com-simplis ./ff-comment.sh create my-org/ff-demo-comment --private
./ff-comment.sh status --repo my-org/ff-demo-comment        # ok, missing or used scenarios
./ff-comment.sh scenarios --repo my-org/ff-demo-comment     # recreate them
./ff-comment.sh set-approvals 1 --repo my-org/ff-demo-comment
./ff-comment.sh help
```

Needs `git`, `gh` (2.40+, logged in), `jq`, `openssl` and `curl`. `create` guides you through the
creation of the GitHub App (one App can serve the three repositories) and its installation, and
checks both. `GITHUB_HOST` only changes the git remote (an SSH alias); the API stays github.com.

## Sources

The scripts are generated: edit `src/`, then run `./build.sh` (`./build.sh --check` fails if a
committed script is not up to date).

- `src/option-*.sh`: what differs between the options (texts, scenario list, S11).
- `src/common.sh`: commands, GitHub App, repository setup, scenario engine.
- `src/files/common/`, `src/files/<option>/`: the files committed in the demo repository
  (placeholders `__DEFAULT_BRANCH__`, `__SCRIPT__`, `__REPO__`...), embedded as heredocs.

The scripts run on bash 3.2 (macOS's `/bin/bash`) and on the GitHub runners.
