#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "build_wt_args produces new-tab segments for each workspace" {
  source "$RCM_LIB/launcher.sh"
  input=$(printf 'delta\t/home/u/repos/cc-ch-ws-delta\ngamma\t/home/u/repos/cc-ch-ws-gamma\n')
  result=$(echo "$input" | build_wt_args "Ubuntu")
  [[ "$result" == *'new-tab --title "delta"'* ]]
  [[ "$result" == *'new-tab --title "gamma"'* ]]
  [[ "$result" == *'wsl.exe -d Ubuntu bash -ilc'* ]]
  [[ "$result" == *"cd '/home/u/repos/cc-ch-ws-delta' && claude --remote-control 'delta'"* ]]
  [[ "$result" == *"cd '/home/u/repos/cc-ch-ws-gamma' && claude --remote-control 'gamma'"* ]]
  # Tab separator is `\;` so wt.exe sees a `;` while bash doesn't split commands
  [[ "$result" == *' \; '* ]]
}

@test "build_wt_args omits -d when distro is empty" {
  source "$RCM_LIB/launcher.sh"
  result=$(printf 'a\t/x\n' | build_wt_args "")
  [[ "$result" == *'wsl.exe bash -ilc'* ]]
  [[ "$result" != *'wsl.exe -d'* ]]
}

@test "build_wt_args handles paths with spaces" {
  source "$RCM_LIB/launcher.sh"
  result=$(printf 'a\t/has space/repo\n' | build_wt_args "Ubuntu")
  [[ "$result" == *"cd '/has space/repo' && claude --remote-control 'a'"* ]]
}

@test "launch_tabs in dry-run mode prints command and does not call wt.exe" {
  source "$RCM_LIB/launcher.sh"
  export RCM_DRY_RUN=1
  result=$(printf 'a\t/x\n' | launch_tabs "Ubuntu")
  [[ "$result" == *'wt.exe new-tab --title "a"'* ]]
}

@test "launch_tabs without dry-run errors when wt.exe is missing from PATH" {
  unset RCM_DRY_RUN
  # env -i clears the env including PATH, then we set PATH to empty. `env`
  # itself needs to find the command-to-exec via the CALLER's PATH, but
  # specifying bash by absolute path sidesteps that lookup entirely so this
  # works regardless of how env handles the rebuilt environment.
  run env -i PATH= HOME="$HOME" /bin/bash -c "source '$RCM_LIB/launcher.sh' && printf 'a\t/x\n' | launch_tabs Ubuntu"
  [ "$status" -ne 0 ]
  [[ "$output" == *"wt.exe not found"* ]]
}

# --- tmux_grouped_attach_cmd (shared by Ghostty and the wt attach helper) ---

@test "tmux_grouped_attach_cmd builds a grouped-session attach with select-window" {
  source "$RCM_LIB/launcher-tmux.sh"
  result=$(tmux_grouped_attach_cmd "rcmtest" "myname")
  [[ "$result" == *'new-session -t "rcmtest"'* ]]
  [[ "$result" == *'select-window -t "myname"'* ]]
  # A literal `\;` argument — tmux reads it as its own command separator.
  [[ "$result" == *' \; '* ]]
  # Must NOT be a bare attach — that's the multi-client window-snap bug.
  [[ "$result" != *'attach -t'* ]]
}

@test "tmux_grouped_attach_cmd honors RCM_TMUX override" {
  source "$RCM_LIB/launcher-tmux.sh"
  result=$(RCM_TMUX="tmux -S /tmp/x.sock" tmux_grouped_attach_cmd rcmtest myname)
  [[ "$result" == 'tmux -S /tmp/x.sock new-session -t "rcmtest"'* ]]
}

# --- session_has_tmux_window ---

@test "session_has_tmux_window is false when the tmux server is absent" {
  source "$RCM_LIB/launcher-tmux.sh"
  export RCM_TMUX="tmux -S /nonexistent/rcm-test-$$.sock"
  export RCM_TMUX_SESSION="rcmtest"
  run session_has_tmux_window "anything"
  [ "$status" -ne 0 ]
}

@test "session_has_tmux_window finds an existing window and rejects a missing one" {
  source "$RCM_LIB/launcher-tmux.sh"
  local sock; sock="$(mktemp -u)"
  export RCM_TMUX="tmux -S $sock"
  export RCM_TMUX_SESSION="rcmtest"
  tmux -S "$sock" new-session -d -s rcmtest -n alpha "sleep 30"
  run session_has_tmux_window "alpha"
  [ "$status" -eq 0 ]
  run session_has_tmux_window "beta"
  local rc=$status
  tmux -S "$sock" kill-server 2>/dev/null || true
  [ "$rc" -ne 0 ]
}
