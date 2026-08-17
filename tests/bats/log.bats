#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "log_sync prints ok line" {
  source "$RCM_LIB/log.sh"
  result=$(log_sync "alpha" "ok" "updated to abc1234 on main")
  [ "$result" = "[sync] alpha   ✓ updated to abc1234 on main" ]
}

@test "log_sync prints warn line" {
  source "$RCM_LIB/log.sh"
  result=$(log_sync "gamma" "warn:checkout" "checkout failed (local changes)")
  [ "$result" = "[sync] gamma   ! checkout failed (local changes)" ]
}

@test "log_sync prints skip line" {
  source "$RCM_LIB/log.sh"
  result=$(log_sync "foo" "skip" "path not found")
  [ "$result" = "[sync] foo     × path not found" ]
}

@test "log_launch prints session count" {
  source "$RCM_LIB/log.sh"
  result=$(log_launch 3)
  [ "$result" = "[launch] opening 3 session(s)..." ]
}
