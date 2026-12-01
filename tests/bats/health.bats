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

# ---------------------------------------------------------------------------
# `failed`: remote control was up (or tried) and is now down.
#
# These markers are the TUI FOOTER, re-rendered on every screen update, so the
# LAST marker in the log is the current state — unlike the one-shot
# `/remote-control is active` message. Classification is therefore by
# recency, not by presence.
# ---------------------------------------------------------------------------

@test "health_log_state: /rc failed -> failed" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  printf '\x1b[38;5;203m/rc failed\x1b[39m\n' > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
}

@test "health_log_state: Remote Control failed -> failed" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  printf 'Remote Control failed\n' > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
}

@test "health_log_state: Remote Control disconnected -> failed" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  printf 'Remote Control disconnected  the server no longer reports this session\n' \
    > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
}

@test "health_log_state: space-collapsed failed marker -> failed" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  printf '\x1b[5G/rc\x1b[9Gfailed\x1b[39m\n' > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
}

@test "health_log_state: /rc reconnecting -> connecting" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # It is retrying, which is the same actionable state as a first connect.
  printf '\x1b[38;5;220m/rc reconnecting\x1b[39m\n' > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "connecting" ]
}

# The two ordering tests below are the whole point of the change: a
# presence-based matcher reports `active` for both, because both logs contain
# the active message.

@test "health_log_state: failed AFTER active -> failed" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # Exactly what a real session looks like once its remote control drops:
  # connect message first, footer turns red later.
  {
    printf '\x1b[5G/remote-control\x1b[22Gis\x1b[25Gactive\x1b[39m\n'
    printf 'Remote Control disconnected  the server no longer reports this session\n'
    printf '\x1b[38;5;203m/rc failed\x1b[39m\n'
  } > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
}

@test "health_log_state: active AFTER failed -> active" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # A session that dropped and then genuinely recovered must not stay `failed`.
  {
    printf '\x1b[38;5;203m/rc failed\x1b[39m\n'
    printf '\x1b[38;5;220m/rc\x1b[68Greconnecting\x1b[39m\n'
    printf '\x1b[5G/remote-control\x1b[22Gis\x1b[25Gactive\x1b[39m\n'
  } > "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
}

@test "health_log_state: start_byte ignores a prior run's failed marker" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  # Mirror of the active case: a relaunch must not inherit the previous run's
  # DEAD footer either, or `--verify` would condemn a session that simply has
  # not printed its status yet. Again the new run appends no marker, so the
  # baseline is what makes the two reads differ.
  printf '\x1b[38;5;203m/rc failed\x1b[39m\n' > "$RCM_LOGS_DIR/a.log"
  local base
  base="$(health_log_size "$RCM_LOGS_DIR/a.log")"
  printf 'relaunched, no status marker yet\n' >> "$RCM_LOGS_DIR/a.log"
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "failed" ]
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log" "$base")" = "unknown" ]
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
  # baseline, then the new run appends output that never reaches a marker.
  #
  # The new run emitting NO marker is what makes this test discriminating.
  # Since state is classified by the last marker, any appended marker would be
  # the last one either way and the baseline would not be observable. This is
  # also the real hazard for `up --verify`: a relaunch that never comes up must
  # not inherit the previous run's healthy footer.
  seed_active "$RCM_LOGS_DIR/a.log"
  local base; base="$(health_log_size "$RCM_LOGS_DIR/a.log")"
  printf 'starting up, no status marker yet\n' >> "$RCM_LOGS_DIR/a.log"
  # Whole-file view still sees the stale active...
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log")" = "active" ]
  # ...but from the baseline the new run has reported nothing.
  [ "$(health_log_state "$RCM_LOGS_DIR/a.log" "$base")" = "unknown" ]
}

@test "health_log_size: missing file is 0, present file is its byte count" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  [ "$(health_log_size "$RCM_LOGS_DIR/nope.log")" -eq 0 ]
  printf '12345' > "$RCM_LOGS_DIR/n.log"
  [ "$(health_log_size "$RCM_LOGS_DIR/n.log")" -eq 5 ]
}

# start_byte is a byte offset, so it can land inside a multibyte character
# (claude's TUI prints plenty of them). Under a UTF-8 locale BSD sed used to
# abort on the broken sequence and the state read as unknown.
@test "health_log_state: start_byte splitting a multibyte char still reads the marker" {
  source "$RCM_LIB/logs.sh"; source "$RCM_LIB/health.sh"
  printf 'あ\x1b[1m/remote-control is active\n' > "$RCM_LOGS_DIR/a.log"
  run env LC_ALL=en_US.UTF-8 bash -c "source '$RCM_LIB/health.sh'; health_log_state '$RCM_LOGS_DIR/a.log' 1"
  [ "$status" -eq 0 ]
  [ "$output" = "active" ]
}

@test "health_log_has_trust_prompt: start_byte splitting a multibyte char still detects it" {
  source "$RCM_LIB/health.sh"
  printf 'あ\x1b[2CIs\x1b[1Cthis\x1b[1Ca\x1b[1Cproject\x1b[1Cyou\x1b[1Ctrust?\n' > "$RCM_LOGS_DIR/a.log"
  run env LC_ALL=en_US.UTF-8 bash -c "source '$RCM_LIB/health.sh'; health_log_has_trust_prompt '$RCM_LOGS_DIR/a.log' 1"
  [ "$status" -eq 0 ]
}
