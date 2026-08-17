#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "ghostty_view_window in dry-run mode prints osascript command and embeds the tmux target" {
  source "$RCM_LIB/viewer-mac.sh"
  export RCM_DRY_RUN=1
  result=$(ghostty_view_window "rcmtest" "myname")
  [[ "$result" == *'osascript -e'* ]]
  [[ "$result" == *'\"rcmtest:myname\"'* ]]
  [[ "$result" == *'tmux attach -t'* ]]
}

@test "ghostty_view_window in dry-run mode embeds the RCM_TMUX override in the inner command" {
  source "$RCM_LIB/viewer-mac.sh"
  export RCM_DRY_RUN=1
  export RCM_TMUX="tmux -S /tmp/rcmtest.sock"
  result=$(ghostty_view_window "rcmtest" "myname")
  [[ "$result" == *'tmux -S /tmp/rcmtest.sock attach -t'* ]]
}

@test "ghostty_view_window in dry-run mode does not require osascript on PATH" {
  run env -i PATH= HOME="$HOME" RCM_DRY_RUN=1 /bin/bash -c "source '$RCM_LIB/viewer-mac.sh' && ghostty_view_window rcmtest myname"
  [ "$status" -eq 0 ]
  [[ "$output" == *'osascript -e'* ]]
}

@test "ghostty_view_window without dry-run errors when osascript is missing from PATH" {
  run env -i PATH= HOME="$HOME" /bin/bash -c "source '$RCM_LIB/viewer-mac.sh' && ghostty_view_window rcmtest myname"
  [ "$status" -ne 0 ]
  [[ "$output" == *"osascript not found"* ]]
}

@test "ghostty_view_window without dry-run invokes RCM_OSASCRIPT stub with the AppleScript payload" {
  source "$RCM_LIB/viewer-mac.sh"
  TMP="$(mktemp -d)"
  cat > "$TMP/fake-osascript" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$TMP/osascript.log"
exit 0
STUB
  chmod +x "$TMP/fake-osascript"
  RCM_OSASCRIPT="$TMP/fake-osascript" ghostty_view_window rcmtest myname
  grep -q -- "-e" "$TMP/osascript.log"
  grep -F -q 'tmux attach -t \"rcmtest:myname\"' "$TMP/osascript.log"
  rm -rf "$TMP"
}
