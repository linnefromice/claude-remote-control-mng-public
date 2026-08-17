#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "build_wt_args produces new-tab segments for each workspace" {
  source "$RCM_LIB/launcher.sh"
  input=$(printf 'alpha\t/home/u/repos/cc-ch-ws-alpha\ngamma\t/home/u/repos/cc-ch-ws-gamma\n')
  result=$(echo "$input" | build_wt_args "Ubuntu")
  [[ "$result" == *'new-tab --title "alpha"'* ]]
  [[ "$result" == *'new-tab --title "gamma"'* ]]
  [[ "$result" == *'wsl.exe -d Ubuntu bash -ilc'* ]]
  [[ "$result" == *"cd '/home/u/repos/cc-ch-ws-alpha' && claude --remote-control 'alpha'"* ]]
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
