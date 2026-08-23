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
# every / and _ in the absolute path with -. Mirrors Claude Code's internal
# convention so we can pre-create the directory.
claude_project_slug() {
  local path="$1"
  local slug="${path//\//-}"
  echo "${slug//_/-}"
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
  local slug
  slug="$(claude_project_slug "$path")"
  mkdir -p "${projects_dir}/${slug}"

  local cfg="${RCM_CLAUDE_CONFIG:-${HOME}/.claude.json}"
  [ -f "$cfg" ] || return 0
  # Already trusted -> don't rewrite claude's live state for nothing.
  if [ "$(jq -r --arg p "$path" \
        '.projects[$p].hasTrustDialogAccepted // false' "$cfg" 2>/dev/null)" = "true" ]; then
    return 0
  fi
  local tmp
  tmp="$(mktemp)" || return 0
  if jq --arg p "$path" \
       '.projects[$p] = ((.projects[$p] // {}) + {hasTrustDialogAccepted: true})' \
       "$cfg" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$cfg"
  else
    rm -f "$tmp"
    echo "rcm: could not pre-trust '$path' in $cfg (claude may prompt on launch)" >&2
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

# Launch from TSV (name<TAB>path) on stdin, dispatching by platform: mac uses
# tmux windows (tmux_launch), wsl uses Windows Terminal tabs (launch_tabs).
# Single source of the platform branch for every launch-family command
# (up/spot/fork/restart). stdin flows through to the chosen launcher.
# Usage: <tsv> | launch_dispatch <distro> <claude_flags> <logs_dir>
launch_dispatch() {
  local distro="$1" claude_flags="$2" logs_dir="$3"
  if [ "$(detect_platform)" = "mac" ]; then
    tmux_launch "$claude_flags" "$logs_dir"
  else
    launch_tabs "$distro" "$claude_flags" "$logs_dir"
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
  # Login shell by default so `claude` is found on PATH the way the user's
  # interactive shell sees it. Tests override with `bash -c` so a stub on
  # PATH wins without the login profile reordering PATH.
  shell_cmd="${RCM_LAUNCH_SHELL:-bash -lc}"

  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    local name path inner
    while IFS=$'\t' read -r name path || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      inner="exec claude --remote-control '$name'$flags_part"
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
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    inner="exec claude --remote-control '$name'$flags_part"
    pre_trust_folder "$path"
    # Idempotent re-up: drop any existing window of the same name first.
    rcm_tmux kill-window -t "$session:$name" 2>/dev/null || true
    if rcm_tmux has-session -t "=$session" 2>/dev/null; then
      rcm_tmux new-window -t "$session" -n "$name" -c "$path" "$shell_cmd \"$inner\""
    else
      rcm_tmux new-session -d -s "$session" -n "$name" -c "$path" "$shell_cmd \"$inner\""
    fi
    if [ -n "$logs_dir" ]; then
      rcm_tmux pipe-pane -o -t "$session:$name" "cat >> '$logs_dir/$name.log'"
    fi
  done
}
