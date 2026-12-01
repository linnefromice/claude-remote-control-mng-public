# tmux launcher for Claude Code Remote Control sessions on macOS (and any
# host with tmux). The Mac analog of lib/launcher.sh's wt.exe `launch_tabs`.
#
# One shared tmux session (default name `rcm`, override RCM_TMUX_SESSION),
# one window per workspace, window name = the (suffix-applied) workspace
# name. tmux panes are ptys, so claude keeps a TTY and does NOT fall back to
# non-interactive `--print` mode — no `script` wrapper is needed here.
#
# Names and paths are validated upstream (validate_session_name /
# validate_session_path: no quotes, `$`, backticks, backslashes, newlines),
# so single-quoting them in the window command is safe.
#
# Requires bash 4+.

# Derive the slug Claude Code uses for ~/.claude/projects/<slug>/: replace
# every / , _ and . in the absolute path with -. Mirrors Claude Code's
# internal convention so we can pre-create the directory.
#
# The dot rule was missing until 2026-08-31 and went unnoticed because the
# only consumer (pre_trust_folder) just mkdir -p'd the result: a wrong name
# created a stray empty dir but broke nothing, since claude reads consent
# from ~/.claude.json keyed by the literal path. `rcm restart --resume`
# actually READS this directory, so the mismatch surfaced there — verified
# against a real transcript dir for a path containing "github.com".
claude_project_slug() {
  local path="$1"
  local slug="${path//\//-}"
  slug="${slug//_/-}"
  echo "${slug//./-}"
}

# Mark <path> as already-trusted for Claude Code so a freshly cloned repo
# doesn't block remote-control on the interactive folder-trust prompt. Two
# steps, because the projects dir alone is NOT enough on current claude
# (measured on 2.1.217, 2026-08-19 — it prompted anyway):
#
#   1. Pre-create ~/.claude/projects/<slug>/ (kept: harmless, and it is where
#      the session transcript lands).
#   2. Set `.projects["<path>"].hasTrustDialogAccepted = true` in
#      ~/.claude.json, which is where claude actually records consent. Keyed
#      by the literal absolute path, not the slug.
#
# Step 2 is best-effort and merges into the existing entry, so unrelated keys,
# other projects, and top-level keys all survive. It never CREATES the config:
# if ~/.claude.json is absent, claude has never run here and rcm won't invent
# the shape of another tool's state file.
#
# CAVEAT: ~/.claude.json is claude's own live state file. Another claude
# process running at the same time holds it in memory and may write its copy
# back, dropping what we set. The window is small (we write before launching),
# but a `--verify` auto-answer is still the backstop.
#
# Skipped when RCM_DRY_RUN=1 (nothing is launched, nothing to pre-trust) or
# when RCM_SKIP_PRETRUST=1 (escape hatch for tests that don't want real dirs).
# RCM_CLAUDE_PROJECTS overrides the projects directory (default
# ~/.claude/projects) and RCM_CLAUDE_CONFIG the config file (default
# ~/.claude.json) so tests can redirect both to a tmp path.
pre_trust_folder() {
  local path="$1"
  [ "${RCM_DRY_RUN:-}" = "1" ] && return 0
  [ "${RCM_SKIP_PRETRUST:-}" = "1" ] && return 0
  local projects_dir="${RCM_CLAUDE_PROJECTS:-${HOME}/.claude/projects}"
  local cfg="${RCM_CLAUDE_CONFIG:-${HOME}/.claude.json}"
  local slug
  slug="$(claude_project_slug "$path")"
  mkdir -p "${projects_dir}/${slug}"

  [ -f "$cfg" ] || return 0
  # Already trusted -> don't rewrite claude's live state for nothing.
  if [ "$(jq -r --arg p "$path" \
        '.projects[$p].hasTrustDialogAccepted // false' "$cfg" 2>/dev/null)" = "true" ]; then
    return 0
  fi
  local tmp
  tmp="$(mktemp)" || return 0
  # Keep jq's own diagnostic: the realistic failure here is not a corrupt
  # file but a lone surrogate escape (half an emoji, e.g. \ud83d) that
  # claude's JSON.parse accepts and jq rejects. Swallowing the reason left
  # users with an unactionable warning and no hint that the file is fine.
  # `|| true` is load-bearing: a bare assignment takes the exit status of the
  # command substitution, so a jq parse error would abort the caller under
  # bin/rcm's `set -euo pipefail` — killing the launch instead of degrading to
  # a warning. Pre-trust is best-effort by design; it must never be fatal.
  local jq_err=""
  jq_err="$(jq --arg p "$path" \
       '.projects[$p] = ((.projects[$p] // {}) + {hasTrustDialogAccepted: true})' \
       "$cfg" 2>&1 > "$tmp")" || true
  if [ -z "$jq_err" ] && [ -s "$tmp" ]; then
    mv "$tmp" "$cfg"
  else
    rm -f "$tmp"
    echo "rcm: could not pre-trust '$path' in $cfg (claude may prompt on launch)" >&2
    if [ -n "$jq_err" ]; then
      printf 'rcm:   %s\n' "$jq_err" >&2
      echo "rcm:   claude itself reads this file fine — jq is the stricter parser here," >&2
      echo "rcm:   so the config is most likely valid and only needs the bad escape removed." >&2
    fi
  fi
}

# Run tmux. RCM_TMUX overrides the binary (and may include flags, e.g.
# `tmux -L rcmtest` or `tmux -S /path/sock`) so tests can target a private
# server without touching the user's tmux.
rcm_tmux() {
  ${RCM_TMUX:-tmux} "$@"
}

# The shared session name.
rcm_tmux_session() {
  echo "${RCM_TMUX_SESSION:-rcm}"
}

# tmux target for window <name> in <session> (default: the shared session).
# The `=` forces an exact name match: a bare `session:name` falls back to a
# prefix match when no window has that exact name, so killing/typing into
# `foo` after its window closed would hit a fork window `foo-2` instead.
rcm_tmux_window() {
  local name="$1" session="${2:-$(rcm_tmux_session)}"
  echo "${session}:=${name}"
}

# True when a tmux window named <name> exists in the shared session. Used to
# decide, per session, whether a command should take the tmux path or fall
# back to the legacy wt wrapper path (see the migration note in the WSL tmux
# backend design). Quiet — a missing tmux server just means "no window".
session_has_tmux_window() {
  local name="$1" session
  session="$(rcm_tmux_session)"
  rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null | grep -qxF "$name"
}

# Emit the tmux command sequence that attaches to <session> through a per-tab
# GROUPED session and then selects <window>. A plain `attach -t session:window`
# selects that window for every client already attached (tmux's shared/
# screen-style default); a grouped session (`new-session -t <session>`) shares
# the windows but keeps its own current-window pointer, so `select-window`
# doesn't disturb other viewers. Verified live 2026-09-04 (see viewer-mac.sh).
#
# Both viewers embed this: Ghostty wraps it in `bash -lc 'exec <cmd>'` inside
# AppleScript (lib/viewer-mac.sh); the WSL wt tab runs it via lib/rcm-attach.sh.
# The `\;` is a literal semicolon ARGUMENT that tmux reads as its own command
# separator. RCM_TMUX overrides the binary (and may carry flags).
tmux_grouped_attach_cmd() {
  local session="$1" window="$2"
  printf '%s new-session -t "%s" \\; select-window -t "%s"' \
    "${RCM_TMUX:-tmux}" "$session" "$window"
}

# Launch from TSV (name<TAB>path) on stdin, dispatching by backend: the tmux
# backend (mac always; wsl when opted in) runs claude in tmux windows
# (tmux_launch); the wt backend opens Windows Terminal tabs (launch_tabs).
# Single source of the backend branch for every launch-family command
# (up/spot/fork/restart). stdin flows through to the chosen launcher.
# Usage: <tsv> | launch_dispatch <distro> <claude_flags> <logs_dir>
launch_dispatch() {
  local distro="$1" claude_flags="$2" logs_dir="$3" batch
  batch="$(cat)"
  if [ "$(rcm_backend)" != "tmux" ]; then
    printf '%s\n' "$batch" | launch_tabs "$distro" "$claude_flags" "$logs_dir"
    return
  fi

  # tmux backend. On mac, claude runs in tmux windows and `rcm view` opens a
  # Ghostty tab on demand — nothing else to do here. On WSL, we ALSO open a
  # Windows Terminal tab per window that ATTACHES to it (wt_view_windows), so
  # the session is visible the same way the wt backend made it visible. Unlike
  # the wt backend, closing that tab only detaches — claude keeps running.
  if [ "$(detect_platform)" != "wsl" ]; then
    printf '%s\n' "$batch" | tmux_launch "$claude_flags" "$logs_dir"
    return
  fi

  # WSL tmux: the buffered TSV feeds both the launch and the viewer.
  printf '%s\n' "$batch" | tmux_launch "$claude_flags" "$logs_dir"
  # Skip the viewer tabs with --no-view / RCM_NO_VIEW=1 (phone-only use). In
  # dry-run tmux_launch already printed its commands; append the wt commands.
  if [ "${RCM_NO_VIEW:-}" != "1" ]; then
    printf '%s\n' "$batch" | wt_view_windows "$distro"
  fi
}

# Launch tmux windows from TSV (name<TAB>path) on stdin.
# Arg 1: extra claude flags (may be empty).
# Arg 2: logs dir (may be empty). When set, each window's pane output is
#        piped to <logs_dir>/<name>.log so `rcm logs` keeps working.
# In RCM_DRY_RUN=1 it prints the tmux commands and touches nothing.
tmux_launch() {
  local claude_flags="${1:-}"
  local logs_dir="${2:-}"
  local session flags_part shell_cmd
  session="$(rcm_tmux_session)"
  if [ -n "$claude_flags" ]; then
    flags_part=" $claude_flags"
  else
    flags_part=""
  fi
  # Windows inherit the tmux server's global environment, which is whatever
  # shell first started the server. If that shell had a different
  # CLAUDE_CONFIG_DIR (e.g. set per folder by direnv), sessions would silently
  # run under another Claude login. So every session pins CLAUDE_CONFIG_DIR to
  # the caller's own value, set or unset (applied after the login profile, so
  # it wins). Every session also drops the API-key / token variables: any of
  # them makes claude skip the subscription login, and Remote Control only
  # works with that login.
  local env_part
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    env_part="export CLAUDE_CONFIG_DIR='$CLAUDE_CONFIG_DIR'; "
  else
    env_part="unset CLAUDE_CONFIG_DIR; "
  fi
  local unset_part="unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN; "
  # Login shell by default so `claude` is found on PATH the way the user's
  # interactive shell sees it. Tests override with `bash -c` so a stub on
  # PATH wins without the login profile reordering PATH.
  shell_cmd="${RCM_LAUNCH_SHELL:-bash -lc}"

  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    local name path inner
    while IFS=$'\t' read -r name path _ || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      inner="${env_part}${unset_part}exec claude --remote-control '$name'$flags_part"
      echo "tmux new-window -t $session -n '$name' -c '$path' $shell_cmd \"$inner\""
    done
    return 0
  fi

  local tmux_bin="${RCM_TMUX:-tmux}"
  tmux_bin="${tmux_bin%% *}"
  if ! command -v "$tmux_bin" >/dev/null 2>&1; then
    echo "rcm: $tmux_bin not found in PATH (rcm up on mac requires tmux)" >&2
    return 1
  fi

  local name path inner
  while IFS=$'\t' read -r name path _ || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    inner="${env_part}${unset_part}exec claude --remote-control '$name'$flags_part"
    pre_trust_folder "$path"
    # Idempotent re-up: drop any existing window of the same name first.
    rcm_tmux kill-window -t "$(rcm_tmux_window "$name" "$session")" 2>/dev/null || true
    if rcm_tmux has-session -t "=$session" 2>/dev/null; then
      rcm_tmux new-window -t "$session" -n "$name" -c "$path" "$shell_cmd \"$inner\""
    else
      rcm_tmux new-session -d -s "$session" -n "$name" -c "$path" "$shell_cmd \"$inner\""
    fi
    if [ -n "$logs_dir" ]; then
      rcm_tmux pipe-pane -o -t "$(rcm_tmux_window "$name" "$session")" "cat >> '$logs_dir/$name.log'"
    fi
  done
}
