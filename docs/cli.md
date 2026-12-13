# frontseat-cli (last updated: 2026-11-14)

`frontseat-cli` is a thin command-line client over the [`/api/v1`
endpoints](api.md). It files tasks into a project's **Planning** column and
lists existing ones, from a terminal or from a Claude Code session. It
cannot start, move, edit or delete tasks; that happens on the board, by a
human. Separately, `evidence add`/`evidence set-status` let the agent report
proof-of-work evidence from *inside* a container-executed run (ADR-0020) —
see [Evidence](#evidence-inside-a-container-run-only) below; they use a
different, auto-provisioned credential and need none of the configuration
the rest of this page describes.

It is one self-contained Python 3 file (3.10 or newer, standard library only)
in [`cli/frontseat-cli`](../cli/frontseat-cli). Decision record:
[ADR-0018](adr/0018-single-file-python-cli.md); the Python floor is
[ADR-0019](adr/0019-cli-python-3-10-floor.md).

API access is a licensed feature: without a license that includes
`api_access`, every command fails with exit code 4.

## Installation

Copy the file onto your `PATH`. That is the whole installation.

```bash
install -m 755 cli/frontseat-cli ~/.local/bin/frontseat-cli
frontseat-cli --version
```

`python3` must be on the `PATH` and be 3.10 or newer; every mainstream Linux
distribution ships one. The `python3` of the macOS command-line developer
tools is 3.9, which CI no longer covers (no 3.9 build exists for its
runners) — install a current Python there, e.g. with Homebrew.

## Configuration

You need three things: the instance URL, a personal access token, and the
project to work in. Create the token in FrontSeat under **Account → API
tokens**.

| Setting | Sources, first match wins |
|---|---|
| Instance URL | `FRONTSEAT_URL` → `"url"` in `.frontseat` → `"url"` in the user config |
| Token | `FRONTSEAT_TOKEN` → `"token"` in the user config |
| Headers | `FRONTSEAT_HEADERS` → `"headers"` in the user config |
| Project | `--project ID` → `FRONTSEAT_PROJECT` → `"project"` in `.frontseat` |

**User config.** `$XDG_CONFIG_HOME/frontseat/config.json`, by default
`~/.config/frontseat/config.json`:

```json
{"url": "https://frontseat.example.com", "token": "fs_pat_…"}
```

Keep it private (`chmod 600`). The CLI warns on stderr whenever it reads a
token from a config file that other users can read.

**`.frontseat`.** A JSON file at the root of a repository (the CLI searches
from the current directory upward) naming the project the repository's tasks
belong to, and optionally the instance URL:

```json
{"project": 12, "url": "https://frontseat.example.com"}
```

It is meant to be committed, so **it must never hold a token**: a `token`
key, or any value starting with `fs_pat_`, is an error (exit 2), never a
fallback. A `headers` key is an error for the same reason: proxy credentials
are secrets too. Projects are identified by their numeric id; `frontseat-cli
project list` shows the ids.

**Behind an authenticating proxy.** If the instance is reachable only through
a proxy that requires its own headers — for example a [Pangolin][pangolin]
tunnel, which lets browsers through after a login but expects non-browser
clients to carry `P-Access-Token-Id` and `P-Access-Token` — set
`FRONTSEAT_HEADERS` to the headers it needs, one `Name: value` per line:

```bash
export FRONTSEAT_HEADERS=$'P-Access-Token-Id: abc\nP-Access-Token: xyz'
frontseat-cli whoami
```

or add them to the user config instead:

```json
{"headers": {"P-Access-Token-Id": "abc", "P-Access-Token": "xyz"}}
```

`Authorization`, `Accept`, `Content-Type`, `Content-Length`, `User-Agent` and
`Host` are refused: the CLI already sends its own, and letting a proxy header
silently override the bearer token would turn into a confusing 401 instead of
a clear configuration error. `whoami` lists the configured header *names*
only; values are never printed, logged, or included in any error message.

[pangolin]: https://github.com/fosrl/pangolin

**TLS.** The CLI uses Python's default certificate verification and has no
option to turn it off. For an instance behind a private CA, point
`SSL_CERT_FILE` (or `SSL_CERT_DIR`) at the CA bundle. Plain `http://` URLs
work as they are. Redirects are not followed, because that would resend the
token to another address. If the URL redirects (typically `http://` to
`https://`), the CLI says where to and exits with 2.

## Commands

Every command takes `--json`, which prints the API's response body unchanged,
and `--help`, which explains purpose, arguments, configuration and exit codes
with an example. That help is the main discovery surface for agents.

### `whoami`

Checks the configuration: instance URL, user, instance role, and where each
setting came from. The token itself is never printed.

```console
$ frontseat-cli whoami
URL:      https://frontseat.example.com  (from FRONTSEAT_URL)
User:     ada  (id 3, member)
Token:    from /home/ada/.config/frontseat/config.json
Headers:  none
Project:  12  (from /home/ada/src/app/.frontseat)
```

### `project list`

```console
$ frontseat-cli project list
12     app
13     website
```

### `task list [--state planning|running|review|done] [--project ID]`

A project's tasks, newest first, without archived or cancelled ones, at most
100.

```console
$ frontseat-cli task list --state planning
#43     planning  Add CSV export
#41     planning  Debounce the search box
```

### `task create --title T [--description D | --description-file PATH|-] [--work-type W] [--project ID]`

Creates a task in Planning, attributed to you, and its timeline records the
token's name. `--description-file -` reads stdin, and file contents are used
byte for byte, so multi-line Markdown arrives intact. `--work-type` is
`code` (default), `design`, `content` or `file`.

```console
$ frontseat-cli task create --title "Add CSV export" --description-file - <<'EOF'
## Context
Users export the archive by hand today.
## Done when
- The archive page offers a CSV download
EOF
Created task #43: Add CSV export
https://frontseat.example.com/projects/12/tasks/43
```

The request is **never retried**. A retry after a timeout could create the
task twice, so on a timeout the CLI tells you to check `task list` first.

## Evidence (inside a container run only)

`evidence add` and `evidence set-status` let the agent running a
container-executed task report proof-of-work evidence and the run's proof
status, mid-run (ADR-0020, [`docs/api.md`](api.md#run-scoped-evidence-callback-apiv1runs-adr-0020)).
They need **none** of the configuration above: `FRONTSEAT_URL` and
`FRONTSEAT_TOKEN` are injected into the container's exec environment
automatically, pointing at this instance with a per-run credential (not the
personal access token the rest of this page uses). Outside a
container-executed run, both commands fail — there is nothing to point them
at by hand.

### `evidence add --file PATH [--caption TEXT] [--criterion TEXT]`

Attaches one screenshot or short video — `.webm`, `.png`, `.jpg`/`.jpeg`,
up to 9MB (kept under GitHub's free-tier video attachment limit) and, for
`.webm`, under 60s. Format and size are checked client-side against the
same allowlist and cap the server enforces, so a bad file fails
immediately with no network round trip; the duration cap is enforced
server-side only (reading the WebM's own duration needs no extra
dependency there, but isn't worth re-implementing in this CLI too), so an
over-long clip fails after one upload with a clear, actionable error.
Best-effort: nothing here blocks the run.

```console
$ frontseat-cli evidence add --file screenshot.png --caption "Login form validates"
Added evidence #7: screenshot.png
```

### `evidence set-status --status provided|partial|not_applicable --reason TEXT`

Records the proof status this run ends with. `--reason` is required either
way — a one-line explanation (e.g. a backend-only change gives
`not_applicable` with a reason, not silence).

```console
$ frontseat-cli evidence set-status --status not_applicable --reason "backend-only refactor, nothing user-visible"
Proof status: not_applicable (backend-only refactor, nothing user-visible)
```

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Other API error: invalid input (422, field errors listed), instance not set up, server error, unexpected response, `container_execution_required` (403) |
| 2 | Usage or configuration: bad arguments, missing URL/token/project, invalid or token-bearing `.frontseat`, a redirecting URL, an evidence file of the wrong type or over the size limit |
| 3 | Authentication failed (401): unknown, revoked or expired token (also covers a missing/expired run token for `evidence`/`proof_status`) |
| 4 | `license_required` (403): the instance's license does not include API access |
| 5 | Not found (404): the project does not exist or you are not a member |
| 6 | Could not reach the instance: connection refused, DNS, TLS or timeout. The message names the exact URL that was tried and the reason in plain words |

Errors go to stderr as `frontseat-cli: error: <message>`, where the message is
the API's own, unchanged. Field errors follow, then a `hint:` line saying what
to do next. Nothing is ever written to stdout on failure.

## The Claude skill

[`cli/skills/frontseat-tasks/`](../cli/skills/frontseat-tasks) teaches Claude
Code to use the CLI. It checks the setup with `whoami`, resolves the project
(asking when there is no `.frontseat`), lists tasks to avoid duplicates, and
creates only the items you approved, one task each, with a description that
stands on its own. It then reports every URL. It contains no URL, token or
project. Install it per project or for your user:

```bash
mkdir -p .claude/skills && cp -R /path/to/frontseat/cli/skills/frontseat-tasks .claude/skills/
# or: cp -R /path/to/frontseat/cli/skills/frontseat-tasks ~/.claude/skills/
```

Then, in a session: *"create a FrontSeat task for each of these three
improvements"*.

The skill's `allowed-tools` pre-approves its four `frontseat-cli` commands, so
Claude Code does not ask before running them, `task create` included. That is
deliberate: a created task only lands in Planning and nothing starts until a
human moves it on the board, so FrontSeat itself is the gate and a permission
prompt in front of it would only add friction. If your Claude Code setup
ignores skill-granted permissions (e.g. managed settings with
`allowManagedPermissionRulesOnly`) or auto mode still blocks the create, add
the rule yourself to `~/.claude/settings.json` (or a project's
`.claude/settings.local.json`):

```json
{ "permissions": { "allow": ["Bash(frontseat-cli task create *)"] } }
```

## Development

The tests use only the standard library and run against a stub HTTP server:

```bash
python3 -m unittest discover -s cli/tests
```

CI runs them in a separate `cli` job on Python 3.10 and 3.12. They are not
part of `mix precommit`, so working on the Elixir app needs no Python.
