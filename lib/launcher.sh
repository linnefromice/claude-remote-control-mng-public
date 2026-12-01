# Windows Terminal launcher for Claude Code Remote Control tabs.
# Requires bash 4+ and (transitively, via build_claude_flags) lib/config.sh.
#
# Quoting strategy:
#   - Outer level uses double quotes so bash assembles tokens correctly when eval'd.
#   - Inner bash -ilc string uses single quotes around path and name.
# We use `bash -ilc` (interactive login) so ~/.bashrc runs in full — the stock
# Ubuntu .bashrc returns early for non-interactive shells, which would skip the
# PATH entries that put `claude` on PATH.
# Constraint: name, path, and distro must not contain single quotes, double
# quotes, dollar signs, backticks, backslashes, or (for distro) spaces.
# Reasonable for our config.

# Build the wt.exe command line from TSV input on stdin.
# Arg 1: distro name (may be empty)
# Arg 2: extra claude flags appended after the `--remote-control 'name'`
#        argument (may be empty). Caller is responsible for validation so
#        the value can't break the inner bash -ilc quoting.
# Arg 3: logs dir (may be empty). When set, claude is wrapped with
#        lib/rcm-launch-claude.sh, which `exec`s `script` (util-linux)
#        so claude runs under a pseudo-TTY while its output is captured
#        to <logs_dir>/<name>.log. A simple `claude ... | tee` would
#        also capture output, BUT the pipe makes claude see its stdout
#        as non-TTY and switch into non-interactive `--print` mode,
#        which then fails for lack of a prompt on stdin.
#
# IMPORTANT for wt.exe quoting:
#   - The inner is passed as a single arg to bash -ilc inside wt.exe.
#   - The inner uses `&&` between statements, never `;`. Windows
#     Terminal's `new-tab` parser treats `;` as a sub-command separator
#     EVEN INSIDE double-quoted strings, so a literal `;` in the inner
#     breaks parsing (wt.exe ends up trying to exec the rest via the
#     default profile — typically cmd — and fails with "file not
#     found", error 0x80070002).
#   - The inner never uses nested double quotes (e.g. directly invoking
#     `script --command "..."` inside the bash -ilc "..."). wt.exe's
#     argument parser doesn't honor escaped inner `\"` reliably and the
#     unbalanced quotes get mis-tokenized. The logs path uses the
#     rcm-launch-claude.sh helper so the entire claude argv flows as
#     positional args (single-quoted), keeping the quoting flat.
# Prints the full command including leading `wt.exe `.
build_wt_args() {
  local distro="$1"
  local claude_flags="${2:-}"
  local logs_dir="${3:-}"
  local first=1
  local out="wt.exe"
  local name path inner wsl_prefix flags_part
  if [ -n "$distro" ]; then
    wsl_prefix="wsl.exe -d $distro"
  else
    wsl_prefix="wsl.exe"
  fi
  if [ -n "$claude_flags" ]; then
    flags_part=" $claude_flags"
  else
    flags_part=""
  fi
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    if [ -n "$logs_dir" ]; then
      # exec the helper with positional args. The helper does cd, builds
      # a printf-%q-quoted command string, runs claude under `script`,
      # and records its own PID in a marker file so `rcm reset` can
      # signal it for in-tab restart. The session name is passed as the
      # 3rd positional (separately from the claude argv) so the helper
      # doesn't have to parse it out.
      inner="exec '$RCM_ROOT/lib/rcm-launch-claude.sh' '$path' '$logs_dir/$name.log' '$name' claude --remote-control '$name'$flags_part"
    else
      inner="cd '$path' && claude --remote-control '$name'$flags_part"
    fi
    if [ $first -eq 1 ]; then
      first=0
    else
      # Literal `\;` so bash passes a single `;` to wt.exe as argument separator
      out+=' \;'
    fi
    out+=" new-tab --title \"$name\" $wsl_prefix bash -ilc \"$inner\""
  done
  echo "$out"
}

# Launch tabs. In dry-run mode prints the command without executing.
# Arg 1: distro name; Arg 2: extra claude flags; Arg 3: logs dir
# (all forwarded to build_wt_args).
launch_tabs() {
  local distro="$1"
  local claude_flags="${2:-}"
  local logs_dir="${3:-}"
  local cmd
  cmd=$(build_wt_args "$distro" "$claude_flags" "$logs_dir")
  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    echo "$cmd"
    return 0
  fi
  if ! command -v wt.exe >/dev/null 2>&1; then
    echo "rcm: wt.exe not found in PATH (rcm up requires Windows Terminal)" >&2
    return 1
  fi
  # eval lets bash tokenize the constructed command and pass `;` (from `\;`)
  # to wt.exe as a literal argument separator
  eval "$cmd"
}

# Open one Windows Terminal tab per session (TSV name<TAB>path on stdin) that
# ATTACHES to that session's window in the shared `rcm` tmux session, via
# lib/rcm-attach.sh. This is the WSL tmux backend's viewer half: tmux_launch
# starts claude in the tmux window, then this opens a tab so the same tab UX
# as the wt backend is preserved — except closing the tab now only detaches.
#
# Arg 1: distro name (may be empty). The `path` column is ignored (the window
# already exists); it is accepted so the same TSV that feeds tmux_launch can be
# piped straight in.
#
# Same wt.exe quoting discipline as build_wt_args: tabs are separated by a
# literal `\;`, the inner is a single `bash -ilc "..."` with no bare `;` and no
# nested `"`. The tmux `;`/quoting needed for the grouped attach lives inside
# rcm-attach.sh, reached here purely through single-quoted positional args.
# Prints the full command including leading `wt.exe `; in RCM_DRY_RUN=1 it only
# prints. Names are validated upstream (no quotes/`$`/backticks/backslashes).
wt_view_windows() {
  local distro="$1"
  local session wsl_prefix out first name path
  session="$(rcm_tmux_session)"
  if [ -n "$distro" ]; then
    wsl_prefix="wsl.exe -d $distro"
  else
    wsl_prefix="wsl.exe"
  fi
  out="wt.exe"
  first=1
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    if [ $first -eq 1 ]; then
      first=0
    else
      out+=' \;'
    fi
    out+=" new-tab --title \"$name\" $wsl_prefix bash -ilc \"exec '$RCM_ROOT/lib/rcm-attach.sh' '$session' '$name'\""
  done
  if [ "$first" -eq 1 ]; then
    # No rows on stdin — nothing to view. Emit nothing (not a bare `wt.exe`).
    return 0
  fi
  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    echo "$out"
    return 0
  fi
  if ! command -v wt.exe >/dev/null 2>&1; then
    echo "rcm: wt.exe not found in PATH (opening tmux viewer tabs requires Windows Terminal; use --no-view to skip)" >&2
    return 1
  fi
  eval "$out"
}

# Build the extra `claude` flag string from defaults.permission_mode.
# Unset / empty → `--dangerously-skip-permissions` (the rcm default).
# Any non-empty value → `--permission-mode '<value>'` (single-quoted so
# shell metacharacters inside the inner `bash -ilc` payload don't
# tokenize — `'` itself is rejected by validate_session_path, making the
# quote-wrap sufficient defense).
# Usage: claude_flags="$(build_claude_flags "$config_path")" || return 1
build_claude_flags() {
  local config_path="$1"
  local mode
  mode="$(config_permission_mode "$config_path")"
  if [ -z "$mode" ]; then
    echo "--dangerously-skip-permissions"
    return 0
  fi
  validate_session_path "$mode" "defaults.permission_mode" || return 1
  # Reject any whitespace: a value with whitespace would tokenize inside
  # the inner `bash -ilc` and pass extra positionals to claude. Covers
  # space, TAB, CR, VT, FF (LF is already blocked by validate_session_path).
  case "$mode" in
    *[[:space:]]*)
      echo "rcm: defaults.permission_mode '$mode' must not contain whitespace" >&2
      return 1 ;;
  esac
  echo "--permission-mode '$mode'"
}
