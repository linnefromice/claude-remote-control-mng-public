#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  export RCM_STATE_FILE="$TMP/session.tsv"
}

teardown() {
  rm -rf "$TMP"
  unset RCM_STATE_FILE
}

@test "state_file_path honors RCM_STATE_FILE" {
  source "$RCM_LIB/state.sh"
  [ "$(state_file_path)" = "$RCM_STATE_FILE" ]
}

@test "state_clear truncates the file and creates parent dir" {
  source "$RCM_LIB/state.sh"
  state_clear
  [ -f "$RCM_STATE_FILE" ]
  [ ! -s "$RCM_STATE_FILE" ]
}

@test "state_append writes name<TAB>path<TAB>ts row" {
  source "$RCM_LIB/state.sh"
  state_clear
  state_append "alpha" "/tmp/alpha"
  run cat "$RCM_STATE_FILE"
  [[ "$output" == "alpha	/tmp/alpha	"* ]]
}

@test "state_append_batch reads TSV from stdin and appends each row" {
  source "$RCM_LIB/state.sh"
  state_clear
  printf 'a\t/x\nb\t/y\n' | state_append_batch
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *"a	/x	"* ]]
  [[ "$output" == *"b	/y	"* ]]
}

@test "state_names emits the name column only" {
  source "$RCM_LIB/state.sh"
  state_clear
  state_append "alpha" "/tmp/alpha"
  state_append "beta" "/tmp/beta"
  run state_names
  [[ "$output" == *"alpha"* ]]
  [[ "$output" == *"beta"* ]]
}

@test "state_read returns empty when no file exists" {
  source "$RCM_LIB/state.sh"
  rm -f "$RCM_STATE_FILE"
  run state_read
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "state_has_name returns 0 when name is present" {
  source "$RCM_LIB/state.sh"
  state_clear
  state_append "alpha" "/tmp/alpha"
  run state_has_name alpha
  [ "$status" -eq 0 ]
  run state_has_name missing
  [ "$status" -ne 0 ]
}

@test "state_remove deletes the named row and preserves others" {
  source "$RCM_LIB/state.sh"
  state_clear
  state_append "alpha" "/tmp/alpha"
  state_append "beta" "/tmp/beta"
  state_remove "alpha"
  run cat "$RCM_STATE_FILE"
  [[ "$output" != *"alpha"* ]]
  [[ "$output" == *"beta"* ]]
}

@test "state_remove is a no-op when name is absent" {
  source "$RCM_LIB/state.sh"
  state_clear
  state_append "alpha" "/tmp/alpha"
  state_remove "missing"
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *"alpha"* ]]
}

@test "state_remove on absent file is a silent no-op" {
  source "$RCM_LIB/state.sh"
  rm -f "$RCM_STATE_FILE"
  run state_remove "anything"
  [ "$status" -eq 0 ]
}

@test "state_append records an optional group as a fourth column" {
  source "$RCM_LIB/state.sh"
  state_append alpha /a grp
  state_append beta /b
  [ "$(awk -F'\t' '$1=="alpha"{print $4}' "$(state_file_path)")" = "grp" ]
  [ "$(awk -F'\t' '$1=="beta"{print NF}' "$(state_file_path)")" = "3" ]
}

@test "state_append_batch applies the group to every row; lookups find them" {
  source "$RCM_LIB/state.sh"
  printf 'a\t/a\nb\t/b\n' | state_append_batch grp
  state_append c /c
  [ "$(state_group_of a)" = "grp" ]
  [ "$(state_group_of c)" = "" ]
  [ "$(state_names_in_group grp | tr '\n' ' ')" = "a b " ]
}
