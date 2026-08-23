# claude-remote-control-mng (`rcm`)

A remote development hub built on Claude Code's Remote Control: a bash CLI that
syncs multiple Git repositories and launches `claude --remote-control` sessions
for each of them — in Windows Terminal tabs on WSL, or a shared tmux session on
macOS — then tracks, inspects, resets, and hands over those sessions from one
place.

## Platforms

The launch family (`up`, `down`, `status`, `spot`, `fork`, `restart`, `reset`,
`view`, `handover`, and `up --verify`) runs on **WSL and macOS**:

| | WSL | macOS |
|---|---|---|
| Backend | Windows Terminal tabs (`wt.exe` + `wsl.exe`) | shared **tmux** session (default `rcm`, override `RCM_TMUX_SESSION`) — one window per workspace |
| pty + logs | `script` (util-linux) | tmux pane (already a pty) + `pipe-pane` |
| `reset` | SIGUSR1 to the wrapper (relaunch in the same tab) | `tmux respawn-window -k` (relaunch in the same window) |

`sync`, `list`, and `logs` are platform-agnostic (Mac / Linux / WSL).
`view` and `handover` are macOS-only.

> **First launch of a freshly cloned repo**: claude shows a one-time
> folder-trust prompt (separate from `--dangerously-skip-permissions`) that
> blocks remote-control until accepted. rcm handles this for you on mac in two
> layers:
>
> - `pre_trust_folder` (`lib/launcher-tmux.sh`) sets
>   `.projects["<path>"].hasTrustDialogAccepted = true` in `~/.claude.json`
>   before launching, which is where claude actually records consent. It merges
>   into the existing entry and never creates the file, so nothing else in
>   claude's state is disturbed. (It also pre-creates
>   `~/.claude/projects/<slug>/`, which on its own is *not* enough — claude
>   2.1.217 prompted anyway.)
> - `rcm up --verify` auto-answers the prompt via `tmux send-keys` if it still
>   shows up.
>
> If a session is `alive` in `rcm status` but never reaches remote-control,
> check for the prompt with `rcm logs <name>` and answer it with
> `tmux send-keys -t rcm:<name> "" Enter` (no attach needed). One known gap: a
> second claude process running concurrently holds `~/.claude.json` in memory
> and can write its copy back over what rcm set.

## Requirements

- bash 4+ (helpers in `lib/` rely on bash 4 array semantics). On macOS, stock
  `/bin/bash` is 3.2 — install a newer one (`brew install bash`) and make sure
  it's the `bash` on `PATH` that runs `rcm`.
- `git`
- `jq`
- `yq` ([mikefarah/yq](https://github.com/mikefarah/yq)) — only required when
  the active config is YAML
- For the launch family, one of:
  - **WSL**: Windows 10/11 + WSL2, Windows Terminal (`wt.exe`), `claude` in
    WSL, and `script` (util-linux) for per-session pty logs.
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
| `rcm up [--no-sync] [--dry-run] [--verify] [--retry N] [--timeout S] [--poll S] [<name>...]` | WSL / macOS | Sync (unless `--no-sync`) then launch `claude --remote-control` for every configured workspace. When one or more bare workspace names are given, only those entries are launched. `--verify` reads each session's log after launch and `rcm reset`s any session that doesn't report remote-control active, retrying up to `--retry` times (`--retry` / `--timeout` / `--poll` each imply `--verify`). See the folder-trust note above for what `--verify` can and cannot prove |
| `rcm spot <name> <path>` | WSL / macOS | Launch a single ad-hoc session. `<path>` may be absolute or relative to `defaults.base_path` |
| `rcm down [--name N] [--force]` | WSL / macOS | Terminate `claude --remote-control` sessions launched by `rcm`. `--name` targets one; `--force` skips the SIGTERM grace period |
| `rcm status [--json]` | WSL / macOS | Print alive/dead status (and PIDs) for each session tracked in the state file |
| `rcm logs <name> [-f] [--path]` | Any | Show the captured stdout/stderr for a tracked session. `-f` live-tails; `--path` prints the log file path only |
| `rcm restart [--dry-run] [<name>...]` | WSL / macOS | Terminate and re-launch tracked sessions, reusing each session's recorded path. With no names, restarts all |
| `rcm fork [--force] [--dry-run] <workspace> [<tag>]` | WSL / macOS | Launch a parallel session for a configured workspace. Name is `<workspace>-<suffix>-<tag>` (tag auto-numbers from 2 if omitted). Useful for a second tab on the same repo — e.g. one for implementation, another for investigation |
| `rcm reset <name>` | WSL / macOS | Relaunch claude **inside the existing tab/window** without closing it — SIGUSR1 to the wrapper on WSL, `tmux respawn-window -k` on macOS. Use when claude itself is in a bad state but the tab + log capture are fine |
| `rcm view [--dry-run] <name>` | macOS | Open a new Ghostty tab attached directly to `<name>`'s tmux window, so you can type into that session immediately |
| `rcm view [--dry-run] --all` | macOS | The plural form: one tab per **configured** session that is currently running, in config order. Configured-but-not-running entries are listed on a `skipped` line; ad-hoc `spot` / `fork` windows are left alone (use `rcm view <name>` for those). Exits non-zero when the tmux session has no windows at all (nothing was launched), but exits 0 when it holds only ad-hoc windows |
| `rcm handover save/apply/<name>` | macOS | Capture a stuck session's context and inject it into a fresh one. `save` asks the running claude to write a handoff note; `apply` resets and primes the new claude with it; the bare form extracts context from the session log (for hard hangs) and applies automatically |

Sessions launched by `rcm up` / `rcm spot` / `rcm restart` capture their
stdout+stderr to `${XDG_STATE_HOME:-$HOME/.local/state}/rcm/logs/<name>.log`
(append mode). `--dry-run` is also accepted on `rcm up` / `rcm spot` as an
explicit flag (equivalent to `RCM_DRY_RUN=1`).

Session state for `rcm down` is tracked at
`${XDG_STATE_HOME:-$HOME/.local/state}/rcm/session.tsv`. Wrapper PID marker
files (used by the **WSL** `rcm reset` to find the bash that runs claude;
macOS reset uses `tmux respawn-window` instead) live alongside it at
`${XDG_STATE_HOME:-$HOME/.local/state}/rcm/wrappers/<name>.info`. Override
either with `RCM_STATE_FILE` / `RCM_WRAPPER_DIR` env vars.

### Choosing between `reset`, `restart`, and `down`

- **`rcm reset <name>`** — claude is misbehaving but the tab is fine. Fast, no
  tab churn; the log file keeps appending.
- **`rcm restart <name>`** — clean slate including the terminal: closes the
  tab/window and opens a new one at the recorded path.
- **`rcm down <name>`** then `rcm spot`/`rcm fork` — retire the session and
  start something different.

### Optional `defaults` knobs

- `defaults.name_suffix` (string) — appended as `<workspace>-<suffix>` to
  every launched session name. Useful to disambiguate Claude Code's Recents
  list when the same workspaces run on multiple machines. Applies to both
  `rcm up` and `rcm spot`. Validated like a session name (no quotes / `$` /
  backticks / backslashes / TAB / newline / regex metacharacters).
- `defaults.permission_mode` (string) — passed through as
  `claude --permission-mode <value>`. If unset, `rcm` launches claude with
  `--dangerously-skip-permissions`.

`rcm down --name` takes the **post-suffix canonical name verbatim** — it does
not auto-suffix. If you change `defaults.name_suffix` between runs, `rcm down`
the old sessions before re-running `rcm up`, otherwise state rows tagged with
the previous suffix accumulate as orphans.

`rcm down` terminates the `claude` process. On WSL it doesn't programmatically
close the Windows Terminal tab (wt.exe has no stable CLI for that) — configure
your wt profile with `"closeOnExit": "graceful"` (or `"automatic"`) to have
tabs disappear when claude exits cleanly. On macOS the tmux window's command
is claude itself (via `exec`), so the window closes automatically when claude
exits, and tmux drops the `rcm` session once its last window is gone.

### Letting Claude drive `rcm`

`CLAUDE.md` documents the conventions for a Claude session running in this
repo to translate natural-language requests like "open a remote-control claude
for X" into `rcm spot` / `rcm fork` invocations — resolving the active config,
searching `base_path` for the repo, and picking a unique session name.

## Repository layout

```
bin/rcm             thin dispatcher: resolves RCM_ROOT, sources lib/, routes cmd_*
lib/
  platform.sh       wsl / mac / linux detection and gating
  dotenv.sh         .env loader (RCM_CONFIG selection)
  config.sh         config resolution, JSON/YAML normalization, name/path validation
  state.sh          session tracking (TSV under $XDG_STATE_HOME/rcm/)
  logs.sh, log.sh   per-session log paths and output formatting
  sync.sh           git sync for every configured workspace
  launcher.sh       WSL backend: builds the wt.exe new-tab command lines
  rcm-launch-claude.sh  WSL wrapper: runs claude under script(1), SIGUSR1 = in-tab reset
  wrappers.sh       WSL wrapper PID marker files (reset targets)
  launcher-tmux.sh  macOS backend: one tmux window per workspace, pipe-pane logs
  health.sh         log-based liveness checks (up --verify, handover)
  viewer-mac.sh     Ghostty attach for `rcm view`
  commands/         one file per subcommand (cmd_sync, cmd_up, ...)
config/workspaces.example.yaml   copy per machine, point RCM_CONFIG at it
tests/bats/         bats-core suite
```

## Testing

```sh
# Install bats-core first (brew install bats-core / apt-get install bats)
bats tests/bats
```

The suite stubs the platform probes (`RCM_PROC_VERSION`, `uname`) and the
external binaries (`wt.exe`, `tmux`, `claude`, `pgrep`, `kill`), so it runs on
any of Mac / Linux / WSL without launching anything real. One test exercises
the Linux-only `/proc`-based PID-reuse guard and skips itself elsewhere.

## License

[MIT](LICENSE)
