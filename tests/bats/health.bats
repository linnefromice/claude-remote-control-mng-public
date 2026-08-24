#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  export RCM_LOGS_DIR="$TMP/logs"
  mkdir -p "$RCM_LOGS_DIR"
}

teardown() {
  rm -rf "$TMP"
  unset RCM_LOGS_DIR
}

# A log line as claude actually emits it: marker text interleaved with
# ANSI cursor-movement escapes. health_log_state must strip these.
seed_active() {
  printf '\x1b[53G\x1b[38;5;114mRemote Control active\x1b[39m\n' > "$1"
}
seed_connecting() {
  printf '\x1b[53G\x1b[38;5;220mRemote Control connecting…\x1b[39m\n' > "$1"
}

@test "health_log_state: active log -> active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_active "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: connecting-only log -> connecting" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_connecting "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "connecting" ]
}

@test "health_log_state: unrelated content -> unknown" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  echo "just some startup noise" > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "unknown" ]
}

# Current claude wording: the remote-control status renders as `/rc active`
# (CSI-colored) and, for connecting, `/rc` then a cursor-move then
# `connecting` (so after CSI stripping the two join as `/rcconnecting`).
seed_active_rc() {
  printf '\x1b[38;5;114m/rc active\x1b[39m\n' > "$1"
}
seed_connecting_rc() {
  printf '\x1b[38;5;220m/rc\x1b[68Gconnecting…\x1b[39m\n' > "$1"
}

@test "health_log_state: /rc active log -> active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_active_rc "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: /rc connecting log -> connecting" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_connecting_rc "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "connecting" ]
}

# The wording claude 2.1.x actually prints once remote control comes up is
# `/remote-control is active` — NOT `/rc active`. Both forms below are copied
# from real session logs: the plain one, and the form the TUI produces when it
# positions each word with a cursor-move escape (CSI stripping then joins them
# as `/remote-controlisactive`). A matcher keyed on `/rc` + `active` misses
# both, which made `up --verify` reset healthy sessions.
seed_active_remote_control() {
  printf '\x1b[38;5;114m/remote-control is active\x1b[39m\n' > "$1"
}
seed_active_remote_control_collapsed() {
  printf '\x1b[5G/remote-control\x1b[22Gis\x1b[25Gactive\x1b[39m\n' > "$1"
}

@test "health_log_state: /remote-control is active log -> active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_active_remote_control "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: space-collapsed /remote-controlisactive -> active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_active_remote_control_collapsed "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: active wins over an earlier connecting line" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # Real logs carry `/rc connecting` first and the active message later, so a
  # matcher that only sees `connecting` would report a healthy session as still
  # connecting forever.
  printf '\x1b[38;5;220m/rc\x1b[68Gconnecting…\x1b[39m\n' > "$RCM_LOGS_DIR/a.log"
  printf '\x1b[5G/remote-control\x1b[22Gis\x1b[25Gactive\x1b[39m\n' >> "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: a /rcm-prefixed slash command is not read as active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # `/rcm-article`, `/rcm-launch-claude` etc. appear in real logs and share the
  # `/rc` prefix — they must not be mistaken for a status marker.
  printf '/rcm-article and /rcm-launch-claude are active topics\n' > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "unknown" ]
}

@test "health_log_state: missing file -> unknown" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  [ "$(health_log_state "$RCM_LOGS_DIR/nope.log")" = "unknown" ]
}

@test "health_wait_active: already-active log returns 0 immediately" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_active "$RCM_LOGS_DIR/alpha.log"
  run health_wait_active "alpha" 1 1
  [ "$status" -eq 0 ]
}

@test "health_wait_active: connecting-only log times out (returns 1)" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  seed_connecting "$RCM_LOGS_DIR/alpha.log"
  run health_wait_active "alpha" 1 1
  [ "$status" -eq 1 ]
}

@test "health_log_state: start_byte ignores a prior run's active marker" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # Simulate `script --append`: an old run left "active"; capture the
  # baseline, then the new run has only appended "connecting…".
  seed_active "$RCM_LOGS_DIR/a.log"
  local base; base="$(health_log_size "$RCM_LOGS_DIR/a.log")"
  seed_connecting_append() { printf 'Remote Control connecting…\n' >> "$1"; }
  seed_connecting_append "$RCM_LOGS_DIR/a.log"
  # Whole-file view still sees the stale active...
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
  # ...but from the baseline it correctly reports only the new run's state.
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log" "$base")" = "connecting" ]
}

@test "health_log_size: missing file is 0, present file is its byte count" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  [ "$(health_log_size "$RCM_LOGS_DIR/nope.log")" -eq 0 ]
  printf '12345' > "$RCM_LOGS_DIR/n.log"
  [ "$(health_log_size "$RCM_LOGS_DIR/n.log")" -eq 5 ]
}
