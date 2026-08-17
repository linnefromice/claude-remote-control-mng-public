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
