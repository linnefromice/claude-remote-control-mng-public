#!/usr/bin/env bats

load '../helpers/setup.bash'

@test "ghostty_view_window in dry-run mode prints osascript command and embeds the tmux target" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/viewer-mac.sh"
  export RCM_DRY_RUN=1
  result=$(ghostty_view_window "rcmtest" "myname")
  [[ "$result" == *'osascript -e'* ]]
  [[ "$result" == *'new-session -t \"rcmtest\"'* ]]
  [[ "$result" == *'select-window -t \"myname\"'* ]]
}

@test "ghostty_view_window in dry-run mode embeds the RCM_TMUX override in the inner command" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/viewer-mac.sh"
  export RCM_DRY_RUN=1
  export RCM_TMUX="tmux -S /tmp/rcmtest.sock"
  result=$(ghostty_view_window "rcmtest" "myname")
  [[ "$result" == *'tmux -S /tmp/rcmtest.sock new-session -t'* ]]
}

@test "ghostty_view_window in dry-run mode does not require osascript on PATH" {
  run env -i PATH= HOME="$HOME" RCM_DRY_RUN=1 /bin/bash -c "source '$RCM_LIB/launcher-tmux.sh' && source '$RCM_LIB/viewer-mac.sh' && ghostty_view_window rcmtest myname"
  [ "$status" -eq 0 ]
  [[ "$output" == *'osascript -e'* ]]
}

@test "ghostty_view_window without dry-run errors when osascript is missing from PATH" {
  run env -i PATH= HOME="$HOME" /bin/bash -c "source '$RCM_LIB/launcher-tmux.sh' && source '$RCM_LIB/viewer-mac.sh' && ghostty_view_window rcmtest myname"
  [ "$status" -ne 0 ]
  [[ "$output" == *"osascript not found"* ]]
}

@test "ghostty_view_window without dry-run invokes RCM_OSASCRIPT stub with the AppleScript payload" {
  source "$RCM_LIB/launcher-tmux.sh"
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
  grep -F -q 'new-session -t \"rcmtest\"' "$TMP/osascript.log"
  grep -F -q 'select-window -t \"myname\"' "$TMP/osascript.log"
  rm -rf "$TMP"
}

# Regression: `tmux attach -t "session:window"` selects that window for the
# WHOLE session, and tmux's default (screen-style) shared-session behavior
# means every other client already attached to that session gets switched
# too. Opening 3 tabs with `rcm view --all` left all 3 showing whatever
# window the LAST attach happened to select. Verified live on 2026-09-04
# against a real tmux server: 3 clients attached via this pattern all ended
# up on the same window, confirmed via `tmux list-clients`.
#
# Fix: attach through a per-tab grouped session (`new-session -t <session>`),
# which shares the target session's windows but keeps its own independent
# current-window pointer, then `select-window` inside that group.
@test "ghostty_view_window's inner command creates a grouped session instead of a bare attach" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/viewer-mac.sh"
  export RCM_DRY_RUN=1
  result=$(ghostty_view_window "rcmtest" "myname")
  [[ "$result" == *'new-session -t \"rcmtest\"'* ]]
  [[ "$result" == *'select-window -t \"myname\"'* ]]
  # Must NOT be a bare attach to the shared session — that's the bug.
  [[ "$result" != *'attach -t \"rcmtest:myname\"'* ]]
}
