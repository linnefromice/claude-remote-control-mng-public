#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "detect_platform returns 'mac' when uname is Darwin" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  result=$(detect_platform)
  [ "$result" = "mac" ]
}

@test "detect_platform returns 'wsl' when /proc/version contains Microsoft" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Linux"; }
  export -f uname
  TMP="$(mktemp -d)"
  echo "Linux version 5.10.0-microsoft-standard-WSL2" > "$TMP/version"
  result=$(RCM_PROC_VERSION="$TMP/version" detect_platform)
  rm -rf "$TMP"
  [ "$result" = "wsl" ]
}

@test "detect_platform returns 'linux' when uname is Linux and not WSL" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Linux"; }
  export -f uname
  TMP="$(mktemp -d)"
  echo "Linux version 5.15.0-generic" > "$TMP/version"
  result=$(RCM_PROC_VERSION="$TMP/version" detect_platform)
  rm -rf "$TMP"
  [ "$result" = "linux" ]
}

@test "detect_platform returns 'linux' when /proc/version is missing" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Linux"; }
  export -f uname
  result=$(RCM_PROC_VERSION=/nonexistent detect_platform)
  [ "$result" = "linux" ]
}

@test "require_platform succeeds when current matches expected" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  run require_platform mac
  [ "$status" -eq 0 ]
}

@test "require_platform fails with message when mismatch" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  run require_platform wsl
  [ "$status" -ne 0 ]
  [[ "$output" == *"only supported on wsl"* ]]
}

@test "require_platform_any succeeds when current matches one of the list" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  run require_platform_any wsl mac
  [ "$status" -eq 0 ]
}

@test "require_platform_any fails when current matches none" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  run require_platform_any wsl linux
  [ "$status" -ne 0 ]
  [[ "$output" == *"mac"* ]]
}

# --- rcm_backend ---

# Force WSL detection for the backend tests.
_force_wsl_backend_test() {
  uname() { echo "Linux"; }
  export -f uname
  TMP_PROC="$(mktemp)"
  echo "Linux version 5.10.0-microsoft-standard-WSL2" > "$TMP_PROC"
  export RCM_PROC_VERSION="$TMP_PROC"
}

@test "rcm_backend is always tmux on mac" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  RCM_WSL_BACKEND=wt run rcm_backend
  [ "$status" -eq 0 ]
  [ "$output" = "tmux" ]
}

@test "rcm_backend defaults to tmux on wsl" {
  source "$RCM_LIB/platform.sh"
  _force_wsl_backend_test
  unset RCM_WSL_BACKEND
  result=$(rcm_backend)
  rm -f "$RCM_PROC_VERSION"
  [ "$result" = "tmux" ]
}

@test "rcm_backend honors RCM_WSL_BACKEND=tmux on wsl" {
  source "$RCM_LIB/platform.sh"
  _force_wsl_backend_test
  result=$(RCM_WSL_BACKEND=tmux rcm_backend)
  rm -f "$RCM_PROC_VERSION"
  [ "$result" = "tmux" ]
}

@test "rcm_backend reads defaults.wsl_backend from config when env is unset" {
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/config.sh"
  _force_wsl_backend_test
  unset RCM_WSL_BACKEND
  local dir; dir="$(mktemp -d)"
  cat > "$dir/ws.json" <<EOF
{"defaults": {"wsl_backend": "tmux"}, "workspaces": []}
EOF
  result=$(RCM_CONFIG="$dir/ws.json" rcm_backend)
  rm -rf "$dir"; rm -f "$RCM_PROC_VERSION"
  [ "$result" = "tmux" ]
}

@test "rcm_backend env var wins over config" {
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/config.sh"
  _force_wsl_backend_test
  local dir; dir="$(mktemp -d)"
  cat > "$dir/ws.json" <<EOF
{"defaults": {"wsl_backend": "wt"}, "workspaces": []}
EOF
  result=$(RCM_CONFIG="$dir/ws.json" RCM_WSL_BACKEND=tmux rcm_backend)
  rm -rf "$dir"; rm -f "$RCM_PROC_VERSION"
  [ "$result" = "tmux" ]
}

@test "rcm_backend warns and falls back to default on an unknown value" {
  source "$RCM_LIB/platform.sh"
  _force_wsl_backend_test
  RCM_WSL_BACKEND=bogus run rcm_backend
  rm -f "$RCM_PROC_VERSION"
  [ "$status" -eq 0 ]
  [[ "$output" == *"unknown wsl backend 'bogus'"* ]]
  # The resolved value (last line) is the safe default.
  [[ "$output" == *"wt"* ]]
}

# --- require_tmux_backend ---

@test "require_tmux_backend succeeds on mac" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Darwin"; }
  export -f uname
  run require_tmux_backend
  [ "$status" -eq 0 ]
}

@test "require_tmux_backend fails on wsl with the wt backend" {
  source "$RCM_LIB/platform.sh"
  _force_wsl_backend_test
  RCM_WSL_BACKEND=wt run require_tmux_backend
  rm -f "$RCM_PROC_VERSION"
  [ "$status" -ne 0 ]
  [[ "$output" == *"needs the tmux backend"* ]]
}

@test "require_tmux_backend succeeds on wsl with the tmux backend" {
  source "$RCM_LIB/platform.sh"
  _force_wsl_backend_test
  RCM_WSL_BACKEND=tmux run require_tmux_backend
  rm -f "$RCM_PROC_VERSION"
  [ "$status" -eq 0 ]
}

@test "require_tmux_backend fails on plain linux" {
  source "$RCM_LIB/platform.sh"
  uname() { echo "Linux"; }
  export -f uname
  RCM_PROC_VERSION=/nonexistent run require_tmux_backend
  [ "$status" -ne 0 ]
}
