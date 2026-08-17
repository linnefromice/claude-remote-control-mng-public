# Per-session log storage helpers. The launcher captures each session's
# stdout + stderr in append mode — via `script` on WSL, `tmux pipe-pane`
# on macOS — so the user can read past output after the tab/window has
# scrolled or closed.

# Resolve the directory where session log files live.
# Order:
#   1. $RCM_LOGS_DIR (absolute)
#   2. $XDG_STATE_HOME/rcm/logs
#   3. $HOME/.local/state/rcm/logs
rcm_logs_dir() {
  if [ -n "${RCM_LOGS_DIR:-}" ]; then
    echo "$RCM_LOGS_DIR"
    return 0
  fi
  local base="${XDG_STATE_HOME:-$HOME/.local/state}"
  echo "$base/rcm/logs"
}

# Return the log file path for a given session name. The file is created
# (and appended to) by the launcher's inner `tee`; the directory is mkdir'd
# upstream by the caller of launch_tabs.
rcm_log_file() {
  local name="$1"
  echo "$(rcm_logs_dir)/$name.log"
}

# Validate a logs-dir path before interpolating it into the launcher's
# bash -ilc inner. The inner wraps the path in single quotes; any single
# quote in the value would terminate that quoting and expose the rest of
# the inner to shell interpretation. We reject the same characters as
# validate_session_path (depends on lib/config.sh being sourced first).
rcm_logs_dir_validated() {
  local dir
  dir="$(rcm_logs_dir)"
  validate_session_path "$dir" "logs dir" || return 1
  echo "$dir"
}
