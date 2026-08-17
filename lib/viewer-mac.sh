# Ghostty (macOS terminal emulator) integration for `rcm view`.
#
# Ghostty 1.3+ exposes an AppleScript dictionary that can open a new
# window/tab running an arbitrary command:
# https://ghostty.org/docs/features/applescript
#
# We use it to attach a fresh Ghostty surface to a specific tmux window
# inside the shared `rcm` tmux session, so a user can jump straight into
# one session's window instead of `tmux attach` + manual window switching.
#
# Requires (on the runtime Mac, not for tests): tmux, osascript (ships
# with macOS), Ghostty >= 1.3.

# Run osascript. RCM_OSASCRIPT overrides the binary (may include a full
# path) so tests can substitute a recording stub without touching the
# user's Ghostty.
rcm_osascript() {
  ${RCM_OSASCRIPT:-osascript} "$@"
}

# Open (or, under RCM_DRY_RUN=1, print) a Ghostty tab/window attached to
# tmux window <name> inside tmux session <session>. Callers must confirm
# the window exists first — this does not re-check.
# Usage: ghostty_view_window <session> <name>
ghostty_view_window() {
  local session="$1" name="$2"
  local tmux_bin="${RCM_TMUX:-tmux}"
  local inner="bash -lc 'exec ${tmux_bin} attach -t \"${session}:${name}\"'"

  # Escape backslashes then double quotes so `inner` embeds safely inside
  # the AppleScript double-quoted string literal below. `inner` has no
  # backslashes today (session/name are validated to exclude them), but
  # escaping unconditionally keeps this correct if that ever changes.
  local as_escaped="${inner//\\/\\\\}"
  as_escaped="${as_escaped//\"/\\\"}"

  local script
  script="tell application \"Ghostty\"
set cfg to new surface configuration
set command of cfg to \"${as_escaped}\"
if (count of windows) > 0 then
new tab in front window with configuration cfg
else
new window with configuration cfg
end if
end tell"

  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    echo "osascript -e '$script'"
    return 0
  fi

  local osascript_bin="${RCM_OSASCRIPT:-osascript}"
  osascript_bin="${osascript_bin%% *}"
  if ! command -v "$osascript_bin" >/dev/null 2>&1; then
    echo "rcm view: $osascript_bin not found (rcm view requires macOS)" >&2
    return 1
  fi

  rcm_osascript -e "$script"
}
