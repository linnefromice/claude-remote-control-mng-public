# Platform detection helpers.
# Requires bash 4+ (used across the project).

# Detect platform: prints one of "mac", "wsl", "linux".
# WSL is detected by /proc/version containing "microsoft" or "wsl"
# (override the path via RCM_PROC_VERSION for testing).
detect_platform() {
  local uname_out
  uname_out="$(uname)"
  case "$uname_out" in
    Darwin)
      echo "mac"
      return 0
      ;;
    Linux)
      local proc_version="${RCM_PROC_VERSION:-/proc/version}"
      if [ -f "$proc_version" ] && grep -qi -E '(microsoft|wsl)' "$proc_version"; then
        echo "wsl"
      else
        echo "linux"
      fi
      return 0
      ;;
    *)
      echo "linux"
      return 0
      ;;
  esac
}

# Exit with error if current platform doesn't match expected.
# Usage: require_platform wsl
require_platform() {
  local expected="$1"
  local current
  current="$(detect_platform)"
  if [ "$current" != "$expected" ]; then
    echo "rcm: this command is only supported on $expected (current: $current)" >&2
    return 1
  fi
}

# Like require_platform but accepts any of several platforms.
# Usage: require_platform_any wsl mac
require_platform_any() {
  local current p
  current="$(detect_platform)"
  for p in "$@"; do
    [ "$current" = "$p" ] && return 0
  done
  echo "rcm: this command is only supported on: $* (current: $current)" >&2
  return 1
}

# Which mechanism hosts claude sessions on this machine: "tmux" or "wt".
#
#   mac   -> always tmux (claude runs in a shared tmux session's windows)
#   wsl   -> RCM_WSL_BACKEND env, then config defaults.wsl_backend, then the
#            default (RCM_WSL_BACKEND_DEFAULT, "tmux"). Set either to "wt" to
#            opt back into the legacy Windows Terminal tab launcher.
#   other -> wt, matching the pre-tmux launch_dispatch fallback.
#
# The config lookup is best-effort and only runs when config.sh is sourced
# (it is, inside bin/rcm), so a bare `source platform.sh` in a unit test still
# resolves via the env var + default. Any value other than tmux/wt is treated
# as invalid: warn and fall back to the default so callers never dispatch on
# a bogus backend.
rcm_backend() {
  local platform
  platform="$(detect_platform)"
  if [ "$platform" = "mac" ]; then
    echo "tmux"
    return 0
  fi
  if [ "$platform" != "wsl" ]; then
    echo "wt"
    return 0
  fi

  local backend="${RCM_WSL_BACKEND:-}"
  if [ -z "$backend" ] && declare -F config_wsl_backend >/dev/null 2>&1 \
     && declare -F resolve_config_path >/dev/null 2>&1; then
    local cfg
    if cfg="$(resolve_config_path 2>/dev/null)" && [ -n "$cfg" ]; then
      cfg="$(config_normalize_to_json "$cfg" 2>/dev/null)" || cfg=""
      [ -n "$cfg" ] && backend="$(config_wsl_backend "$cfg" 2>/dev/null)"
    fi
  fi
  [ -z "$backend" ] && backend="${RCM_WSL_BACKEND_DEFAULT:-tmux}"

  case "$backend" in
    tmux|wt) echo "$backend" ;;
    *)
      echo "rcm: unknown wsl backend '$backend' (expected tmux or wt); using ${RCM_WSL_BACKEND_DEFAULT:-tmux}" >&2
      echo "${RCM_WSL_BACKEND_DEFAULT:-tmux}" ;;
  esac
}

# Gate for commands that drive claude through tmux (handover/view,
# and the resume/reset keystroke paths). Allowed on mac and wsl, but only when
# the tmux backend is in effect — the wt backend has no way to inject input.
require_tmux_backend() {
  require_platform_any wsl mac || return 1
  if [ "$(rcm_backend)" != "tmux" ]; then
    echo "rcm: this command needs the tmux backend, but this machine uses wt." >&2
    echo "rcm: on WSL, set RCM_WSL_BACKEND=tmux (or defaults.wsl_backend: tmux) and relaunch the session with \`rcm restart\`." >&2
    return 1
  fi
}
