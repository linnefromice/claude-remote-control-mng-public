# Working in this repository with Claude

This repository is **claude-remote-control-mng** (`rcm`) — a bash CLI that
syncs multiple Git repos and launches `claude --remote-control` sessions in
windows of a shared tmux session (macOS and WSL; WSL can opt back into the
legacy Windows Terminal tab launcher with `RCM_WSL_BACKEND=wt`).

The sections below tell Claude how to (a) help operate `rcm` itself and (b)
act as the natural-language front end for ad-hoc `rcm spot` launches.

## Tools at your disposal

- `bin/rcm sync` — git-sync every configured workspace.
- `bin/rcm list` — print configured workspaces and their on-disk status.
- `bin/rcm up [--no-sync] [<name>...]` — launch configured workspaces. With one or
  more bare names, only those are launched (rest of config skipped).
  Add `--verify` when you care that the sessions actually came up: it waits
  for each log to report remote-control active and `rcm reset`s the ones
  that don't (`--retry N` / `--timeout S` / `--poll S` tune it and each
  implies `--verify`). Prefer this over launching and eyeballing `rcm
  status`, which only proves the process exists. Read the caveat in
  `lib/health.sh` first: a locally-active-yet-cloud-stale session still
  classifies as active, so `--verify` catches "never started" and "stuck
  connecting", not "unreachable from the phone".
- `bin/rcm down [--name N]... [--group G] [--force]` — terminate sessions
  launched by `rcm`. `--name` may be repeated; `--group` stops every session
  launched with `--group G` (`up` / `spot` / `fork` accept `--group`).
- `bin/rcm spot <name> <path>` — ad-hoc launch of a single `claude --remote-control` tab.
- `bin/rcm status [--json] [--activity]` — alive/dead state of tracked
  sessions. Use `--json` when you need to parse the result (e.g., to check if
  a specific session is still up before deciding to `down` or relaunch).
  `--activity` adds what each live claude is doing (`working` / `idle` /
  `asking` on a choice menu / `new`), read from its transcript.
- `bin/rcm logs <name>` — show stdout/stderr captured from a session. `-f`
  live-tails, `--path` prints the log file path only. Useful for asking
  "what did claude say in tab X" after the terminal buffer scrolled.
- `bin/rcm restart [--resume] [<name>...]` — `rcm down` + relaunch using the
  same recorded path. No name → restarts everything tracked. `--resume`
  (tmux backend) types `/resume <uuid>` into the new claude so it continues
  the previous conversation; it refuses when that conversation is mid-turn.
- `bin/rcm fork <workspace> [<tag>]` — launch a parallel session on a
  configured workspace. Use when the user wants two sessions on the
  same repo (e.g. "implementation" + "investigation"). Pass the bare
  workspace name (same convention as `rcm spot` / `rcm up`); the
  resulting session is `<workspace>-<suffix>-<tag>` (auto-numbered
  from 2 if `<tag>` omitted — the primary `<workspace>-<suffix>` is
  the implicit "1").
- `bin/rcm reset <name>` — relaunch claude **inside** the existing
  tab/window without closing it. Use when the user reports a transient
  cloud error / cache overrun on a specific session and wants to reset
  just claude (the tab, the wrapper, and the log file all keep going).
  Distinct from `rcm restart`, which closes the tab and opens a new one.
- `bin/rcm view <name>` — tmux backend (mac, or WSL): open a new Ghostty
  tab (mac) or Windows Terminal tab (WSL) attached directly to `<name>`'s
  tmux window inside the shared `rcm` tmux session, so the user can type into that session immediately instead
  of `tmux attach -t rcm` + manual window switching. Use this when the
  user wants to actually interact with a running mac session, not just
  watch its log (`rcm logs -f`) or reset claude inside it (`rcm reset`).
- `bin/rcm view --all` — the plural form: one tab per **configured**
  session that is currently running, in config order. Use it when the
  user wants the whole set they launched with `rcm up` made visible
  instead of naming each one. Scope is the intersection of the config's
  names and the tmux session's windows, so:
    - configured but not running → listed on one `skipped` line, not opened;
    - running but NOT in the config → left alone. `rcm spot` / `rcm fork`
      windows are ad-hoc, so reach for `rcm view <name>` for those. If the
      user asks for "everything" and an ad-hoc session is up, say which ones
      `--all` will miss rather than assuming they meant it.
  Two empty cases differ deliberately: no tmux windows at all is treated as
  "nothing was launched" and exits non-zero, while a session holding only
  ad-hoc windows prints a note and exits 0. Takes `--dry-run`.
- `bin/rcm handover <save|apply> <name>` — tmux backend: capture a stuck
  session's context and inject it into a fresh session. `save` while
  claude is still interactive; `apply` to reset + prime the new claude;
  the bare `rcm handover <name>` form extracts context from the session
  log (hard-hang fallback) and applies automatically.

## Choosing between `rcm reset`, `rcm restart`, and `rcm down`+relaunch

- **`rcm reset <name>`** — claude is misbehaving but the tab is fine.
  Sends SIGUSR1 to the wrapper; the wrapper kills claude and spawns a
  fresh one in the same pty / log file. Fast, no tab churn.
- **`rcm restart <name>`** — you want a clean slate including the
  terminal. Closes the tab (via claude SIGTERM → wrapper exits →
  closeOnExit) and opens a brand-new tab. Use after a wt profile
  change, after editing the launcher, or when reset alone isn't
  enough.
- **`rcm down <name>`** then **`rcm spot`/`rcm fork`** — you want to
  retire the current session entirely and start something different
  (different workspace, different tag).

`rcm status` will list 3 PIDs per reset-capable session (wrapper bash +
`script` child + claude). All three are expected — the wrapper is the
SIGUSR1 target; `script` provides the pty; claude is the
`--remote-control` endpoint.

## Choosing between `rcm fork` and `rcm spot`

Both subcommands add an ad-hoc session, but their inputs and intent differ.
When the user asks for "another session on X" / "a second tab for X":

1. **First check whether `X` is in the active config** — `bin/rcm list`
   shows the configured workspaces (already suffix-applied).
2. **If `X` IS in the config** → use `rcm fork <X> [<tag>]`. The path is
   resolved from the config and the name slots naturally next to the
   primary as `<X>-<suffix>-<tag>`. This is the common case for "I want
   one tab for implementation, another for investigation on the same
   repo I'm already running."
3. **If `X` is NOT in the config** (commented-out or never added) →
   search `base_path` per the "Operating `rcm spot`" section below and
   use `rcm spot`. The session won't be tied to a config entry; treat
   it as fully ad-hoc.

Don't pass already-suffixed names. Both subcommands reject e.g.
`rcm fork myrepo-dev` (when `name_suffix` is `dev`) because the suffix
is appended internally.

Read the source under `bin/` and `lib/` before suggesting changes — the codebase
is small enough that you can fit it in one pass.

## Operating `rcm spot` via natural language

When the user, from inside a Claude session running in this repo, asks for
something like "open a remote-control claude for `some-repo`", treat that as
a request to run `rcm spot`. Follow this procedure:

### 1. Resolve the active config

`bin/rcm` finds the active config via `resolve_config_path` (lib/config.sh):
`RCM_CONFIG` env var first (loaded from `.env` if present), then
`$XDG_CONFIG_HOME/rcm/workspaces.json`, then `$HOME/.config/rcm/workspaces.json`.
Don't grep `.env` directly — it can be absent on machines using XDG.

The harness's Bash tool spawns a fresh shell per invocation, so you must
run the resolution in a single shell command:

```sh
bash -c 'source lib/dotenv.sh && dotenv_load .env; source lib/config.sh && resolve_config_path'
```

Capture that output as `CONFIG` and reuse it for subsequent commands.

### 2. Extract `defaults.base_path`

```sh
jq -r '.defaults.base_path' "$CONFIG"
```

Local clones live under this directory (e.g.
`/home/you/repository/github.com`). The convention is two directory levels
deep: `<base_path>/<org>/<repo>/.git`. The find command in the next step
uses `-prune` and works at any depth, so unusual nesting is handled too.

### 3. Search for the requested repository

Search under `base_path` for git repositories whose directory name matches the
user's request (case-insensitive, substring match is fine):

```sh
find "$base_path" -type d -name .git -prune 2>/dev/null \
  | sed 's:/\.git$::' \
  | grep -i "<user-supplied-token>"
```

- `-name .git -prune` walks the tree without descending into matches, which is
  the fast canonical form and doesn't impose a depth cap. Any nesting level
  works.
- Strip the `/.git` suffix to get the workspace path.
- Multiple matches → pick by closest substring match on the repo basename, and
  if still ambiguous, ask the user which one. **Never guess silently.**
- Zero matches → tell the user no candidates were found under `base_path`
  rather than launching a wrong path.

### 4. Decide the `<name>`

Default to `basename` of the matched path (e.g.
`/.../some-org/my-repo` → `my-repo`). If the user explicitly named the
session, use that instead. Names must be unique among currently-tracked
sessions — `bin/rcm list` only shows configured workspaces, not live ones,
so check the state file directly:

```sh
awk -F'\t' '$1 != "" { print $1 }' "${XDG_STATE_HOME:-$HOME/.local/state}/rcm/session.tsv" 2>/dev/null
```

If the name is already there, either pick a different one or pass `--force`
to `rcm spot` to replace the existing row.

### 5. Launch

```sh
bin/rcm spot <name> <absolute-path>
```

Relative paths under `base_path` also work (`bin/rcm spot my-repo some-org/my-repo`)
and are preferred when you can express them, since they're shorter and stable
across machines.

### 6. After launching

Confirm the session by mentioning the tab title and the path. If the user then
wants to close it: `bin/rcm down --name <name>` (or `bin/rcm down` for all).

## Name-suffix convention

If `defaults.name_suffix` is set in the active config (e.g. `"dev"`), every
session rcm launches is renamed `<base>-<suffix>` — both `rcm up`'s
config-driven workspaces AND `rcm spot`'s ad-hoc launches. So when the user
says "open a remote-control for `my-repo`":

1. You search and find the path under `base_path` (see step 3 above).
2. You call `bin/rcm spot my-repo <path>` — pass the **bare** name; rcm
   appends the suffix itself.
3. The resulting Recents entry, the tab title, and the state row all
   read `my-repo-dev`. `bin/rcm list` also prints the suffixed name
   (load_config applies the suffix before emitting).
4. To stop it later: `bin/rcm down --name my-repo-dev`.

**Asymmetry to remember:** `rcm spot` auto-applies the suffix; `rcm down
--name` does NOT — it takes the value verbatim. Always pass the canonical
post-suffix name to `down`. State file rows, `rcm list`, and Recents all
agree on the post-suffix name, so when in doubt, copy from there.

If you change `defaults.name_suffix` (or remove it) between runs, stop the
old sessions first (`rcm down`) before the next `rcm up` — otherwise rows
tagged with the previous suffix linger in state as orphans.

## Constraints worth knowing

- The whole launch family — `up`, `down`, `status`, `spot`, `fork`,
  `restart`, `reset` (and `up --verify`) — works on **WSL and macOS**. Both
  use a shared **tmux** session (`lib/launcher-tmux.sh`) — one window per
  workspace, session named `rcm` (override `RCM_TMUX_SESSION`). On WSL,
  `rcm up` also opens a Windows Terminal tab attached to each window (skip
  with `--no-view`); closing that tab only detaches. `rcm_backend`
  (`lib/platform.sh`) picks the backend: always `tmux` on mac; on WSL `tmux`
  unless `RCM_WSL_BACKEND=wt` / `defaults.wsl_backend: wt` selects the legacy
  Windows Terminal tab launcher (`lib/launcher.sh`). The gate is
  `require_platform_any wsl mac`; tmux-only commands use
  `require_tmux_backend`. Notable specifics:
    - `down`/`status` are backend-agnostic (they find/kill claude via
      `pgrep -f "claude --remote-control <name>"`); `up`/`spot`/`fork`/
      `restart` go through `launch_dispatch`, which branches on the backend.
    - `reset` decides per session: a tmux window is respawned with
      `tmux respawn-window -k` (relaunch claude in the same window;
      pipe-pane log survives); a legacy wt session is signalled via the
      wrapper + SIGUSR1 marker.
    - Target tmux windows with `rcm_tmux_window` (`session:=name`). A bare
      `session:name` falls back to a prefix match, so a command aimed at a
      closed `foo` would hit the fork `foo-2`.
    - `up --verify` works on both: it reads each session's log (fed by
      `pipe-pane` on the tmux backend, `script` on wt) and classifies it via
      `health_log_state` as `active` / `connecting` / `failed` / `unknown`.
      Two things to know before trusting or debugging it:
        - The status markers are the TUI **footer**, re-rendered constantly,
          so state comes from the LAST marker in the window — not from whether
          a marker is present anywhere. A session that connected and later
          dropped reads `failed`, which is the point.
        - claude has used three active wordings (`Remote Control active`,
          `/rc active`, and on 2.1.x the common `/remote-control is active`).
          If `--verify` ever reports FAILED for sessions that plainly work,
          check `health_log_state` against a real log before believing it —
          that exact bug shipped once.
      `failed` means claude reported the connection dropped. `rcm reset` often
      fixes it, but not when the log says `OAuth token unavailable` — that
      needs `/login` inside the session. `rcm status` is unaffected by any of
      this (it uses pgrep, not the log), so `alive` + `failed` is a normal and
      important combination: the process is up, the phone can't reach it.
  macOS needs **bash 4+** (`brew install bash`; stock `/bin/bash` is 3.2 and
  the codebase uses bash-4 features) and **tmux** on PATH. `bin/rcm`
  re-execs itself under a Homebrew bash when started by 3.2 (`RCM_BASH`
  points it elsewhere).
  NOTE: a freshly cloned repo shows claude's folder-trust prompt on first
  launch (separate from `--dangerously-skip-permissions`), which blocks
  remote-control until accepted. rcm handles it in two layers on the tmux
  backend:
  `pre_trust_folder` (`lib/launcher-tmux.sh`) sets
  `.projects["<path>"].hasTrustDialogAccepted = true` in `~/.claude.json`
  before launch — that key, not `~/.claude/projects/<slug>/`, is what claude
  reads as consent (2.1.217 prompted with only the dir present). It merges into
  the existing entry, skips when already true, and never creates the file. Then
  `rcm up --verify` (`lib/commands/up.sh`) auto-answers via `tmux send-keys` if
  the prompt appears anyway. The prompt's default option is "No, exit", so it
  sends `Down` and then `Enter` as two separate calls — a bare Enter kills
  claude.
  Two things to remember when debugging this: a concurrently-running claude can
  write its in-memory `~/.claude.json` back over what rcm set; and the symptom
  is `rcm status` reporting `alive` while `health_log_state` stays `unknown`.
  Answer it manually with `tmux send-keys -t rcm:<name> Down` then
  `tmux send-keys -t rcm:<name> Enter`.
  When matching claude's TUI output in a log, remember the TUI positions each
  word with a cursor-move escape, so CSI stripping joins words with NO spaces
  (`Isthisaprojectyoucreatedoroneyoutrust?`). Both `health_log_state` and
  `health_log_has_trust_prompt` allow `[[:space:]]*` between words for this
  reason — any new log matcher must too.
- The launcher uses `wsl.exe -d <distro> bash -ilc "..."`. Session names must
  not contain quotes, dollar signs, backticks, backslashes, TAB, newline, or
  regex metacharacters (`. * + ? [ ] ( ) { } | ^`). Paths have the same rule
  except regex metachars are allowed. `validate_session_name` /
  `validate_session_path` in `lib/config.sh` enforce this for both
  config-driven workspaces (`rcm up`) and ad-hoc launches (`rcm spot`).
- `rcm down` terminates the **claude process** (the wt tab remains visible if
  the user's Windows Terminal profile has `closeOnExit: graceful`; on `automatic`
  the tab closes automatically). It does not close the tab via wt itself
  because Windows Terminal has no stable CLI for closing a specific tab.

## Config file formats

Configs can be either `.json` or `.yaml` / `.yml`. The on-disk format is
opaque to the rest of the codebase: `resolve_config_path` returns the
original path, then `config_normalize_to_json` (lib/config.sh) converts
YAML to a temp JSON file via `yq -o=json` and the rest of the pipeline
operates on JSON unchanged. YAML is preferred when the user wants to
comment out workspace entries instead of deleting them.

## Style for changes to this repo

- Bash 4+; `set -euo pipefail` at the top of executables.
- Source helpers from `lib/`; keep `bin/rcm` thin (dispatcher + cmd_*).
- All new behavior gets a bats test under `tests/bats/`.
- Don't add features beyond what's been agreed in the conversation.
