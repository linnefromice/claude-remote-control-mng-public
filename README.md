# claude-remote-control-mng (`rcm`)

A remote development hub built on Claude Code's Remote Control: a bash CLI that
syncs multiple Git repositories and launches `claude --remote-control` sessions
for each of them — in windows of a shared tmux session on macOS and WSL — then
tracks, inspects, resets, and hands over those sessions from one place.

## Platforms

The launch family (`up`, `down`, `status`, `spot`, `fork`, `restart`, `reset`,
and `up --verify`) runs on **WSL and macOS**. Both host claude in windows of a
shared tmux session; they differ only in how you *see* a window:

| | WSL | macOS |
|---|---|---|
| Backend | shared **tmux** session (default `rcm`, override `RCM_TMUX_SESSION`) — one window per workspace | same |
| Viewer | one Windows Terminal tab per window, attached to it (`rcm up` opens them; `rcm view` reopens one). Closing a tab only detaches — claude keeps running | Ghostty tab via `rcm view` (on demand) |
| pty + logs | tmux pane (already a pty) + `pipe-pane` | same |
| `reset` | `tmux respawn-window -k` (relaunch in the same window) | same |

> **Legacy Windows Terminal backend (opt-out).** Before the tmux backend, WSL
> ran each session as its own Windows Terminal tab under `script`
> (util-linux), with no way to inject input from `rcm` (so
> `restart --resume`, `view` and `handover` did not work there). That launcher
> is still available: set `RCM_WSL_BACKEND=wt` (env) or
> `defaults.wsl_backend: wt` (config) to use it. `rcm down` the old sessions
> before switching backends. The default on WSL is `tmux`.

`sync`, `list`, and `logs` are platform-agnostic (Mac / Linux / WSL).
`view` and `handover` run on **WSL (tmux backend) and macOS** — they drive the
tmux window, opening a Ghostty tab on mac or a Windows Terminal tab on WSL.

> **First launch of a freshly cloned repo**: claude shows a one-time
> folder-trust prompt (separate from `--dangerously-skip-permissions`) that
> blocks remote-control until accepted. rcm handles this for you on the tmux
> backend (mac and WSL) in two layers:
>
> - `pre_trust_folder` (`lib/launcher-tmux.sh`) sets
>   `.projects["<path>"].hasTrustDialogAccepted = true` in `~/.claude.json`
>   before launching, which is where claude actually records consent. It merges
>   into the existing entry and never creates the file, so nothing else in
>   claude's state is disturbed. (It also pre-creates
>   `~/.claude/projects/<slug>/`, which on its own is *not* enough — claude
>   2.1.217 prompted anyway.)
> - `rcm up --verify` auto-answers the prompt via `tmux send-keys` if it still
>   shows up. The prompt's default option is "No, exit", so it moves the
>   highlight to "Yes" before confirming.
>
> If a session is `alive` in `rcm status` but never reaches remote-control,
> check for the prompt with `rcm logs <name>` and answer it with
> `tmux send-keys -t rcm:<name> Down` then `tmux send-keys -t rcm:<name> Enter`
> (no attach needed). One known gap: a
> second claude process running concurrently holds `~/.claude.json` in memory
> and can write its copy back over what rcm set.
>
> The legacy `wt` backend does **not** pre-trust, so a freshly cloned repo
> there stalls on the prompt with no keystroke path to answer it — one more
> reason the tmux backend is the WSL default.

## Requirements

- bash 4+ (helpers in `lib/` rely on bash 4 array semantics). On macOS, stock
  `/bin/bash` is 3.2 — install a newer one (`brew install bash`). When `rcm`
  is started by bash 3.2 (e.g. `/bin` comes first on `PATH`), it re-execs
  itself under `/opt/homebrew/bin/bash` or `/usr/local/bin/bash` if present;
  point `RCM_BASH` at another bash 4+ otherwise.
- `git`
- `jq`
- `yq` ([mikefarah/yq](https://github.com/mikefarah/yq)) — only required when
  the active config is YAML
- `python3` — only for `rcm board serve`
- For the launch family, one of:
  - **WSL** (tmux backend, the default): Windows 10/11 + WSL2, `tmux` and
    `claude` on `PATH` inside WSL (`apt install tmux`), and Windows Terminal
    (`wt.exe`) for the viewer tabs.
    - Legacy `wt` backend (`RCM_WSL_BACKEND=wt`): Windows Terminal (`wt.exe`),
      `claude` in WSL, and `script` (util-linux) for per-session pty logs. No
      tmux required.
  - **macOS**: `tmux` and `claude` on `PATH`. tmux panes are already ptys, so
    no `script` is needed; logs are captured via `pipe-pane`.

## Setup

1. Clone this repo.
2. Copy the example config and edit it so paths match your local clones:

   ```sh
   cp config/workspaces.example.yaml config/workspaces.mymachine.yaml
   ```

   Both JSON and YAML are supported. YAML is recommended when you want to
   temporarily disable a workspace by commenting it out:

   ```yaml
   defaults:
     distro: Ubuntu                # WSL only
     base_path: /home/you/repository/github.com
     # name_suffix: dev            # optional; tags every session with -dev
     # permission_mode: auto       # optional; overrides --dangerously-skip-permissions
   workspaces:
     - name: active
       path: org/active
     # - name: paused
     #   path: org/paused
   ```

   When the config is YAML, `yq` must be on PATH. Multi-document YAML (`---`
   separators) is rejected — keep the config a single document.

3. Copy `.env.example` to `.env` and set `RCM_CONFIG` to the config for this
   machine. (If `RCM_CONFIG` is unset, rcm falls back to
   `$XDG_CONFIG_HOME/rcm/workspaces.{json,yaml,yml}` then `~/.config/rcm/`.)
4. Add `bin/` to your `PATH` (or run `./bin/rcm` directly).

Per-machine `.env` and `config/workspaces.*.{json,yaml}` are gitignored; only
the example config is committed.

## Commands

| Command | OS | Action |
|---|---|---|
| `rcm sync` | Mac / Linux / WSL | Run `git sync` on every configured repo |
| `rcm list` | Mac / Linux / WSL | Print configured workspaces and their on-disk status |
| `rcm up [--no-sync] [--no-view] [--dry-run] [--verify] [--retry N] [--timeout S] [--poll S] [--group G] [<name>...]` | WSL / macOS | Sync (unless `--no-sync`) then launch `claude --remote-control` for every configured workspace. On WSL a Windows Terminal viewer tab is opened per window; `--no-view` (or `RCM_NO_VIEW=1`) skips that for phone-only use. When one or more bare workspace names are given, only those entries are launched. A name may also be `<org>/<repo>` or a GitHub URL, resolved to the configured workspace at `<base_path>/<org>/<repo>`; an unknown name prints close matches from the config and from repos on disk, and launches nothing. Workspaces whose claude is already running are skipped. `--verify` reads each session's log after launch and `rcm reset`s any session that doesn't report remote-control active, retrying up to `--retry` times (`--retry` / `--timeout` / `--poll` each imply `--verify`). See the folder-trust note above for what `--verify` can and cannot prove |
| `rcm spot [--group G] <name> <path>` | WSL / macOS | Launch a single ad-hoc session. `<path>` may be absolute or relative to `defaults.base_path` |
| `rcm down [--name N... \| --group G] [--force]` | WSL / macOS | Terminate `claude --remote-control` sessions launched by `rcm`. `--name` targets one (repeat it to stop several); `--group` targets the sessions launched with `--group G`; `--force` skips the SIGTERM grace period |
| `rcm status [--json] [--activity]` | WSL / macOS | Print alive/dead status (and PIDs) for each session tracked in the state file. `--json` emits machine-readable output. `--activity` adds what each live claude is doing, read from its transcript — `working` (tool call or response in flight), `idle` (turn finished or interrupted), `asking` (parked on a choice menu), `new` — and how long ago the transcript last changed |
| `rcm logs <name> [-f] [--path]` | Any | Show the captured stdout/stderr for a tracked session. `-f` live-tails; `--path` prints the log file path only |
| `rcm restart [--dry-run] [--resume [--force]] [<name>...]` | WSL / macOS (`--resume` needs the tmux backend) | Terminate and re-launch tracked sessions, reusing each session's recorded path. With no names, restarts all. `--resume` hands each relaunched session back its previous claude conversation: it waits for Remote Control to come up, then types `/resume <uuid>` into the tmux window. The uuid comes from a sidecar at `${XDG_STATE_HOME:-$HOME/.local/state}/rcm/resume/<name>.uuid`, else from the newest transcript under `~/.claude/projects/<slug>/`. Refuses when the conversation is not parked on a completed turn (`--force` overrides, losing the in-flight turn) and when two tracked sessions share one workspace path (an `rcm fork`), since the newest transcript is then ambiguous — write the sidecar by hand to disambiguate |
| `rcm fork [--force] [--dry-run] [--group G] <workspace> [<tag>]` | WSL / macOS | Launch a parallel session for a configured workspace. Name is `<workspace>-<suffix>-<tag>` (tag auto-numbers from 2 if omitted). Useful for a second tab on the same repo — e.g. one for implementation, another for investigation |
| `rcm reset <name>` | WSL / macOS | Relaunch claude **inside the existing window/tab** without closing it — `tmux respawn-window -k` on the tmux backend, SIGUSR1 to the wrapper on the legacy `wt` backend. Use when claude itself is in a bad state but the window + log capture are fine |
| `rcm view [--dry-run] <name>` | WSL (tmux) / macOS | Open a new terminal tab attached directly to `<name>`'s tmux window (Ghostty on mac, Windows Terminal on WSL), so you can type into that session immediately. Each tab attaches through its own grouped tmux session, so opening several tabs doesn't make them all snap to one window |
| `rcm view [--dry-run] --all` | WSL (tmux) / macOS | The plural form: one tab per **configured** session that is currently running, in config order. Configured-but-not-running entries are listed on a `skipped` line; ad-hoc `spot` / `fork` windows are left alone (use `rcm view <name>` for those). Exits non-zero when the tmux session has no windows at all (nothing was launched), but exits 0 when it holds only ad-hoc windows |
| `rcm handover save/apply/<name>` | WSL (tmux) / macOS | Capture a stuck session's context and inject it into a fresh one. `save` asks the running claude to write a handoff note; `apply` resets and primes the new claude with it; the bare form extracts context from the session log (for hard hangs) and applies automatically |
| `rcm board serve\|once\|path` | WSL / macOS | A read-only board of sessions waiting for an answer / just finished / working, for a tablet. See [Board](#board-read-only-status-for-a-tablet) |

Sessions launched by `rcm up` / `rcm spot` / `rcm restart` capture their
stdout+stderr to `${XDG_STATE_HOME:-$HOME/.local/state}/rcm/logs/<name>.log`
(append mode). `--dry-run` is also accepted on `rcm up` / `rcm spot` as an
explicit flag (equivalent to `RCM_DRY_RUN=1`).

`rcm up` / `rcm spot` / `rcm fork` take `--group G` to record the launched
sessions under a group (a fourth state column, kept across `restart` and shown
by `status`), so a batch started for one task can be stopped with
`rcm down --group G` without touching the rest.

Session state for `rcm down` is tracked at
`${XDG_STATE_HOME:-$HOME/.local/state}/rcm/session.tsv`. On the tmux backend
`rcm status` lists one PID per session (claude in the tmux pane); on the legacy
`wt` backend it lists three (the wrapper bash that `rcm reset` signals, its
`script` pty child, and claude). Wrapper PID marker files (used only by the
`wt` backend's `rcm reset`) live alongside it at
`${XDG_STATE_HOME:-$HOME/.local/state}/rcm/wrappers/<name>.info`. Override
these with the `RCM_STATE_FILE` / `RCM_WRAPPER_DIR` / `RCM_LOGS_DIR` env vars.

Every tmux-launched session pins `CLAUDE_CONFIG_DIR` to the value (set or
unset) of the shell that ran `rcm`, and unsets `ANTHROPIC_API_KEY` /
`ANTHROPIC_AUTH_TOKEN` / `CLAUDE_CODE_OAUTH_TOKEN`. tmux windows otherwise
inherit whatever environment first started the tmux server, and any of those
token variables makes claude skip the subscription login that Remote Control
needs.

**Closing a Windows Terminal tab on the WSL tmux backend only detaches the
tmux client — claude keeps running in its tmux window.** Use
`rcm status --activity` to find sessions still working and `rcm down` /
`rcm down --group` to stop them.

### Choosing between `reset`, `restart`, and `down`

- **`rcm reset <name>`** — claude is misbehaving but the window is fine. Fast,
  no tab churn; the log file keeps appending.
- **`rcm restart <name>`** — clean slate including the terminal: closes the
  window/tab and opens a new one at the recorded path. Add `--resume` to keep
  the conversation.
- **`rcm down --name <name>`** then `rcm spot`/`rcm fork` — retire the session
  and start something different.

### Optional `defaults` knobs

- `defaults.name_suffix` (string) — appended as `<workspace>-<suffix>` to
  every launched session name. Useful to disambiguate Claude Code's Recents
  list when the same workspaces run on multiple machines. Applies to both
  `rcm up` and `rcm spot`. Validated like a session name (no quotes / `$` /
  backticks / backslashes / TAB / newline / regex metacharacters).
- `defaults.permission_mode` (string) — passed through as
  `claude --permission-mode <value>`. If unset, `rcm` launches claude with
  `--dangerously-skip-permissions`.
- `defaults.wsl_backend` (`tmux` | `wt`) — which launcher WSL uses. Default
  `tmux`. Set `wt` to fall back to the legacy launcher. The `RCM_WSL_BACKEND`
  env var overrides this; both are ignored on macOS (always tmux).

Related env vars: `RCM_WSL_BACKEND` (see above), `RCM_NO_VIEW=1` (WSL tmux
backend: launch without opening viewer tabs; same as `rcm up --no-view`),
`RCM_TMUX_SESSION` (shared tmux session name, default `rcm`), `RCM_TMUX`
(tmux binary + flags, e.g. `tmux -L rcmtest`).

`rcm down --name` takes the **post-suffix canonical name verbatim** — it does
not auto-suffix. If you change `defaults.name_suffix` between runs, `rcm down`
the old sessions before re-running `rcm up`, otherwise state rows tagged with
the previous suffix accumulate as orphans.

`rcm down` terminates the `claude` process. On the tmux backend the tmux
window's command is claude itself (via `exec`), so the window closes
automatically when claude exits, and tmux drops the `rcm` session once its
last window is gone; a WSL viewer tab attached to that window then closes too.
On the legacy `wt` backend, `rcm down` doesn't programmatically close the
Windows Terminal tab (wt.exe has no stable CLI for that) — configure your wt
profile with `"closeOnExit": "graceful"` (or `"automatic"`) to have tabs
disappear when claude exits cleanly.

### Letting Claude drive `rcm`

`CLAUDE.md` documents the conventions for a Claude session running in this
repo to translate natural-language requests like "open a remote-control claude
for X" into `rcm spot` / `rcm fork` invocations — resolving the active config,
searching `base_path` for the repo, and picking a unique session name.

## Board (read-only status for a tablet)

`rcm board serve` shows which sessions are **waiting for an answer**, which
**just finished** (working → idle) and which are **working**, in large type for
a tablet across the room, with a sound on each change. It reads
`rcm status --json --activity` every 10 s and writes names and states only —
never replies, paths or prompts. Nothing on the board can drive a session.

```sh
rcm board serve                      # 127.0.0.1:8765, refresh 10 s (needs python3)
```

It binds to `127.0.0.1` only. To reach it from a tablet, put something you
trust in front of it — for example, on a [Tailscale](https://tailscale.com/)
tailnet: `tailscale serve --bg --https=8765 http://127.0.0.1:8765` (never
`tailscale funnel`, which would make it public).

- `rcm board once` writes `status.json` once; `rcm board path` prints the
  directory (`RCM_BOARD_DIR`, default
  `${XDG_STATE_HOME:-~/.local/state}/rcm/board`).
- The page's labels are in Japanese. Tap **音** once to allow sound (browser
  autoplay rule). **読み上げ** reads "X が質問しています / 終わりました"
  aloud; off by default.
- "終わった" (finished) and "見た" (seen) live in the tablet's `localStorage`;
  the server keeps no state.

## Repository layout

```
bin/rcm             thin dispatcher: resolves RCM_ROOT, sources lib/, routes cmd_*
lib/
  platform.sh       wsl / mac / linux detection, backend selection and gating
  dotenv.sh         .env loader (RCM_CONFIG selection)
  config.sh         config resolution, JSON/YAML normalization, name/path validation
  state.sh          session tracking (TSV under $XDG_STATE_HOME/rcm/)
  logs.sh, log.sh   per-session log paths and output formatting
  sync.sh           git sync for every configured workspace
  launcher-tmux.sh  tmux backend: one tmux window per workspace, pipe-pane logs
  launcher.sh       legacy wt backend: builds the wt.exe new-tab command lines
  rcm-launch-claude.sh  wt wrapper: runs claude under script(1), SIGUSR1 = in-tab reset
  wrappers.sh       wt wrapper PID marker files (reset targets)
  health.sh         log-based liveness checks (up --verify, restart --resume, handover)
  transcript.sh     reads claude's transcripts (status --activity)
  resume.sh         conversation id lookup and /resume injection (restart --resume)
  viewer-mac.sh     Ghostty attach for `rcm view`
  viewer-wsl.sh, rcm-attach.sh  Windows Terminal attach for `rcm view` / `rcm up` on WSL
  commands/         one file per subcommand (cmd_sync, cmd_up, ...)
share/board/        the static page `rcm board` serves
config/workspaces.example.yaml   copy per machine, point RCM_CONFIG at it
tests/bats/         bats-core suite
tests/js/           node tests for the board's logic
```

## Testing

```sh
# Install bats-core first (brew install bats-core / apt-get install bats)
bats tests/bats
node --test tests/js/board.test.js
```

The suite stubs the platform probes (`RCM_PROC_VERSION`, `uname`) and the
external binaries (`wt.exe`, `tmux`, `claude`, `pgrep`, `kill`), so it runs on
any of Mac / Linux / WSL without launching anything real. One test exercises
the Linux-only `/proc`-based PID-reuse guard and skips itself elsewhere.

## License

[MIT](LICENSE)
