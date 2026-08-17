# Wrapper-PID marker file helpers. rcm-launch-claude.sh writes its own
# PID into <wrappers_dir>/<name>.info on startup so `rcm reset <name>`
# can find the wrapper and signal it (SIGUSR1) to relaunch claude in
# place without closing the wt tab.

# Resolve the directory where wrapper marker files live.
# Order:
#   1. $RCM_WRAPPER_DIR (absolute)
#   2. $XDG_STATE_HOME/rcm/wrappers
#   3. $HOME/.local/state/rcm/wrappers
rcm_wrappers_dir() {
  if [ -n "${RCM_WRAPPER_DIR:-}" ]; then
    echo "$RCM_WRAPPER_DIR"
    return 0
  fi
  local base="${XDG_STATE_HOME:-$HOME/.local/state}"
  echo "$base/rcm/wrappers"
}

# Return the marker file path for a session name. The file may not
# exist yet (it's created on first launch of the new-style wrapper).
rcm_wrapper_info_file() {
  local name="$1"
  echo "$(rcm_wrappers_dir)/${name}.info"
}
