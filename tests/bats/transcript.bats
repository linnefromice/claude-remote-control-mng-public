#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  export RCM_STATE_FILE="$TMP/session.tsv"
  export RCM_RESUME_DIR="$TMP/resume"
  export RCM_CLAUDE_PROJECTS="$TMP/projects"
  source "$RCM_LIB/launcher-tmux.sh"; source "$RCM_LIB/state.sh"
  source "$RCM_LIB/resume.sh"; source "$RCM_LIB/transcript.sh"
  PROJ="$TMP/projects/-w-repo"
  mkdir -p "$PROJ"
}

teardown() {
  rm -rf "$TMP"
  unset RCM_STATE_FILE RCM_RESUME_DIR RCM_CLAUDE_PROJECTS
}

@test "transcript_for_session picks the newest transcript for a session's path" {
  state_append alpha /w/repo
  echo '{}' > "$PROJ/old.jsonl"; touch -t 202001010000 "$PROJ/old.jsonl"
  echo '{}' > "$PROJ/new.jsonl"
  [ "$(transcript_for_session alpha)" = "$PROJ/new.jsonl" ]
}

@test "transcript_for_session errors for an untracked name" {
  run transcript_for_session nobody
  [ "$status" -ne 0 ]
  [[ "$output" == *"not a tracked session"* ]]
}

@test "transcript_for_session refuses to guess when two sessions share the path" {
  state_append alpha /w/repo
  state_append alpha-2 /w/repo
  echo '{}' > "$PROJ/new.jsonl"
  run transcript_for_session alpha
  [ "$status" -ne 0 ]
  [[ "$output" == *"2 sessions share /w/repo"* ]]
}

@test "transcript_for_session uses the resume sidecar when the path is shared" {
  state_append alpha /w/repo
  state_append alpha-2 /w/repo
  echo '{}' > "$PROJ/mine.jsonl"; touch -t 202001010000 "$PROJ/mine.jsonl"
  echo '{}' > "$PROJ/theirs.jsonl"
  resume_uuid_save alpha mine
  [ "$(transcript_for_session alpha)" = "$PROJ/mine.jsonl" ]
}

@test "transcript_last_text returns the last assistant text, skipping tool-only records" {
  cat > "$TMP/t.jsonl" <<'J'
{"type":"user","message":{"role":"user","content":"hi"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"first"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"line a"},{"type":"text","text":"line b"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{}}]}}
J
  run transcript_last_text "$TMP/t.jsonl"
  [ "$output" = $'line a\nline b' ]
}

@test "transcript_last_text tolerates a truncated trailing line" {
  printf '%s\n%s' '{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}' '{"type":"assist' > "$TMP/t.jsonl"
  run transcript_last_text "$TMP/t.jsonl"
  [ "$output" = "done" ]
}

act() { printf '%s\n' "$@" > "$TMP/a.jsonl"; transcript_activity "$TMP/a.jsonl"; }

@test "transcript_activity: end_turn is idle even with trailing system records" {
  [ "$(act '{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"ok"}]}}' '{"type":"system"}' '{"type":"attachment"}')" = "idle" ]
}

@test "transcript_activity: pending tool call or in-flight response is working" {
  [ "$(act '{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"Bash"}]}}')" = "working" ]
  [ "$(act '{"type":"assistant","message":{"stop_reason":null,"content":[{"type":"text","text":"..."}]}}')" = "working" ]
}

@test "transcript_activity: a submitted prompt or tool result is working" {
  [ "$(act '{"type":"user","message":{"content":"do it"}}')" = "working" ]
  [ "$(act '{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]}}')" = "working" ]
}

@test "transcript_activity: AskUserQuestion is asking" {
  [ "$(act '{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion"}]}}')" = "asking" ]
}

@test "transcript_activity: an interrupted turn is idle" {
  [ "$(act '{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}')" = "idle" ]
}

@test "transcript_activity: only meta records is new" {
  [ "$(act '{"type":"system"}' '{"type":"mode"}')" = "new" ]
}

@test "status activity adds a fixed launch and transcript identity" {
  source "$RCM_LIB/commands/status.sh"
  state_append alpha /w/repo
  echo '{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}' > "$PROJ/uuid.jsonl"
  _rcm_down_pgrep() { return 0; }
  local row launch
  launch="$(state_read | cut -f3)"
  row="$(_rcm_status_activity_json alpha "{\"launched_at\":\"$launch\"}")"
  [ "$(jq -r .id <<< "$row")" = "$launch:uuid" ]
  [ "$(jq -r .activity <<< "$row")" = idle ]
}

@test "status activity leaves unresolved Claude identity null" {
  source "$RCM_LIB/commands/status.sh"
  state_append alpha /w/repo
  run _rcm_status_activity_json alpha '{"launched_at":"fixed"}'
  [ "$status" -eq 0 ]
  [ "$(jq -r .id <<< "$output")" = null ]
}
