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
