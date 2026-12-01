#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  export RCM_BOARD_DIR="$TMP/board"
}

@test "rcm board once writes status.json with sessions, host and time" {
  RCM_BOARD_STATUS_CMD='echo "[{\"name\":\"a-mac\",\"state\":\"alive\",\"activity\":\"asking\",\"runtime\":\"claude\",\"transcript_age_seconds\":3,\"path\":\"/secret\"}]"' \
    run rcm board once
  [ "$status" -eq 0 ]
  run jq -r '.sessions[0].name, .sessions[0].activity, (.host|length>0), (.generated_at|test("Z$"))' "$RCM_BOARD_DIR/status.json"
  [ "${lines[0]}" = "a-mac" ]
  [ "${lines[1]}" = "asking" ]
  [ "${lines[2]}" = "true" ]
  [ "${lines[3]}" = "true" ]
  [ -f "$RCM_BOARD_DIR/index.html" ]
  [ -f "$RCM_BOARD_DIR/board.js" ]
}

@test "rcm board once does not copy paths or other fields to the board" {
  RCM_BOARD_STATUS_CMD='echo "[{\"name\":\"a\",\"state\":\"alive\",\"activity\":\"idle\",\"runtime\":\"claude\",\"path\":\"/secret\",\"pids\":[1]}]"' \
    run rcm board once
  [ "$status" -eq 0 ]
  run grep -c secret "$RCM_BOARD_DIR/status.json"
  [ "$output" = "0" ]
}

@test "rcm board once keeps the previous status.json when status fails" {
  RCM_BOARD_STATUS_CMD='echo "[]"' run rcm board once
  [ "$status" -eq 0 ]
  before="$(cat "$RCM_BOARD_DIR/status.json")"
  RCM_BOARD_STATUS_CMD='echo "not json"' run rcm board once
  [ "$status" -ne 0 ]
  [[ "$output" == *"kept the previous status.json"* ]]
  [ "$(cat "$RCM_BOARD_DIR/status.json")" = "$before" ]
  run bash -c "ls -A '$RCM_BOARD_DIR' | grep -c '^\.status\.' || true"
  [ "$output" = "0" ]
}

@test "rcm board serve rejects a non-integer port or interval" {
  run rcm board serve --port abc
  [ "$status" -ne 0 ]; [[ "$output" == *"--port must be an integer"* ]]
  run rcm board serve --port 70000
  [ "$status" -ne 0 ]
  run rcm board serve --interval 0
  [ "$status" -ne 0 ]; [[ "$output" == *"--interval must be a positive integer"* ]]
}

@test "rcm board path prints RCM_BOARD_DIR" {
  run rcm board path
  [ "$status" -eq 0 ]
  [ "$output" = "$RCM_BOARD_DIR" ]
}

@test "board page logic passes its node tests" {
  command -v node >/dev/null 2>&1 || skip "node not installed"
  run node --test "$RCM_ROOT/tests/js/board.test.js"
  [ "$status" -eq 0 ]
}
