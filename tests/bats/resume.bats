#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  export RCM_RESUME_DIR="$TMP/resume"
}

teardown() {
  rm -rf "$TMP"
  unset RCM_RESUME_DIR
}

@test "rcm_resume_file honors RCM_RESUME_DIR" {
  source "$RCM_LIB/resume.sh"
  [ "$(rcm_resume_file alpha)" = "$RCM_RESUME_DIR/alpha.uuid" ]
}

@test "resume_uuid_save then resume_uuid_load round-trips the uuid" {
  source "$RCM_LIB/resume.sh"
  resume_uuid_save alpha "105a7fbf-f1ae-42eb-8eaa-8205bf40218b"
  [ "$(resume_uuid_load alpha)" = "105a7fbf-f1ae-42eb-8eaa-8205bf40218b" ]
}

@test "resume_uuid_load returns non-zero when no sidecar exists" {
  source "$RCM_LIB/resume.sh"
  run resume_uuid_load never-launched
  [ "$status" -ne 0 ]
}

@test "resume_transcript_dir derives claude's project dir from a workspace path" {
  source "$RCM_LIB/launcher-tmux.sh"; source "$RCM_LIB/resume.sh"
  export RCM_CLAUDE_PROJECTS="$TMP/projects"
  [ "$(resume_transcript_dir /a/b_c/repo)" = "$TMP/projects/-a-b-c-repo" ]
}

@test "resume_newest_uuid picks the most recently modified transcript" {
  source "$RCM_LIB/launcher-tmux.sh"; source "$RCM_LIB/resume.sh"
  export RCM_CLAUDE_PROJECTS="$TMP/projects"
  local dir="$TMP/projects/-a-repo"
  mkdir -p "$dir"
  echo '{}' > "$dir/old-1111.jsonl"
  echo '{}' > "$dir/new-2222.jsonl"
  touch -t 202001010000 "$dir/old-1111.jsonl"
  [ "$(resume_newest_uuid /a/repo)" = "new-2222" ]
}

@test "resume_newest_uuid returns non-zero when the project dir has no transcript" {
  source "$RCM_LIB/launcher-tmux.sh"; source "$RCM_LIB/resume.sh"
  export RCM_CLAUDE_PROJECTS="$TMP/projects"
  mkdir -p "$TMP/projects/-a-repo"
  run resume_newest_uuid /a/repo
  [ "$status" -ne 0 ]
}

@test "resume_last_stop_reason reports end_turn for a completed turn" {
  source "$RCM_LIB/resume.sh"
  local f="$TMP/t.jsonl"
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn"}}' > "$f"
  [ "$(resume_last_stop_reason "$f")" = "end_turn" ]
}

@test "resume_last_stop_reason skips trailing non-message records" {
  source "$RCM_LIB/resume.sh"
  local f="$TMP/t.jsonl"
  {
    printf '%s\n' '{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn"}}'
    printf '%s\n' '{"type":"system","sessionId":"x"}'
    printf '%s\n' '{"type":"artifact-autoreact-ledger","sessionId":"x"}'
  } > "$f"
  [ "$(resume_last_stop_reason "$f")" = "end_turn" ]
}

@test "resume_last_stop_reason reports none when the transcript has no message records" {
  source "$RCM_LIB/resume.sh"
  local f="$TMP/t.jsonl"
  printf '%s\n' '{"type":"system","sessionId":"x"}' > "$f"
  [ "$(resume_last_stop_reason "$f")" = "none" ]
}

@test "resume_send types /resume <uuid> then sends Enter separately" {
  source "$RCM_LIB/launcher-tmux.sh"; source "$RCM_LIB/resume.sh"
  cat > "$TMP/fake-tmux" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TMP/tmux.log"
exit 0
STUB
  chmod +x "$TMP/fake-tmux"
  export RCM_TMUX="$TMP/fake-tmux"
  export RCM_TMUX_SESSION=rcmtest
  resume_send myname 105a7fbf
  grep -Fqx 'send-keys -t rcmtest:=myname /resume 105a7fbf' "$TMP/tmux.log"
  grep -Fqx 'send-keys -t rcmtest:=myname Enter' "$TMP/tmux.log"
}

# These two helpers pipe through jq/ls, and `set -o pipefail` turns a failing
# first stage into a failing assignment. They happen to be safe today only
# because every caller wraps them in a command substitution, and bash's
# `inherit_errexit` is off by default so that subshell drops errexit. Pin the
# stronger contract instead: neither may abort a caller running under
# `set -euo pipefail`, however it is called.

@test "resume_last_stop_reason does not abort an errexit caller on a truncated transcript" {
  local f="$TMP/t.jsonl"
  {
    printf '%s\n' '{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn"}}'
    printf '%s'   '{"type":"assistant","message":{"role":"assist'
  } > "$f"
  run bash -c "set -euo pipefail; source '$RCM_LIB/resume.sh'; resume_last_stop_reason '$f'; echo REACHED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"end_turn"* ]]
  [[ "$output" == *"REACHED"* ]]
}

@test "resume_newest_uuid does not abort an errexit caller when no transcript exists" {
  export RCM_CLAUDE_PROJECTS="$TMP/projects"
  mkdir -p "$TMP/projects/-a-repo"
  run bash -c "set -euo pipefail; source '$RCM_LIB/launcher-tmux.sh'; source '$RCM_LIB/resume.sh'; resume_newest_uuid /a/repo || echo NOUUID; echo REACHED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOUUID"* ]]
  [[ "$output" == *"REACHED"* ]]
}
