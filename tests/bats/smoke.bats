#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "rcm with no config exits non-zero with guidance" {
  unset RCM_CONFIG
  HOME="$(mktemp -d)" run rcm
  [ "$status" -ne 0 ]
  [[ "$output" == *"no config found"* ]]
}

@test "RCM_ROOT resolves to repo root" {
  [ -f "$RCM_ROOT/bin/rcm" ]
}
