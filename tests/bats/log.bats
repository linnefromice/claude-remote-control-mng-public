#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "log_sync prints ok line" {
  source "$RCM_LIB/log.sh"
  result=$(log_sync "delta" "ok" "updated to abc1234 on main")
  [ "$result" = "[sync] delta   ✓ updated to abc1234 on main" ]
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

# log_health — the `up --verify` per-session summary line.
#
# The `failed` wording matters operationally: a session whose remote control
# reported `failed` needs a different action from one that never printed a
# status at all (a dropped connection may need `/login`, not another reset),
# and before this distinction existed the summary said only "no Remote
# Control active" for both.

@test "log_health prints an active line" {
  source "$RCM_LIB/log.sh"
  result=$(log_health "delta" active)
  [[ "$result" == *"[verify]"* ]]
  [[ "$result" == *delta* ]]
  [[ "$result" == *active* ]]
}

@test "log_health reports a timeout with no marker as FAILED with the timeout and reset count" {
  source "$RCM_LIB/log.sh"
  result=$(log_health "delta" unknown 20 1)
  [[ "$result" == *FAILED* ]]
  [[ "$result" == *20s* ]]
  [[ "$result" == *"1 resets"* ]]
}

@test "log_health names a dropped remote control when the last state was failed" {
  source "$RCM_LIB/log.sh"
  result=$(log_health "delta" failed 20 1)
  [[ "$result" == *FAILED* ]]
  # Must say the connection dropped, not "never came up"...
  [[ "$result" == *disconnected* ]]
  # ...and point at the log, where the reason (e.g. OAuth) is written.
  [[ "$result" == *"rcm logs"* ]]
}
