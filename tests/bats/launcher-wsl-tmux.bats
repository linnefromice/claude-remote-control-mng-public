#!/usr/bin/env bats
# WSL tmux backend: the launch path opens claude in tmux windows (like mac) and
# then attaches a Windows Terminal viewer tab per window (unlike mac, which uses
# `rcm view` on demand). All of this only kicks in under RCM_WSL_BACKEND=tmux;
# with the default wt backend the launch path is unchanged (covered by cli.bats).

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/clean/.git" "$TMP/feature/.git" "$TMP/bin"
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "feature", "path": "$TMP/feature"}
  ]
}
EOF
  export RCM_CONFIG="$TMP/workspaces.json"
  export RCM_STATE_FILE="$TMP/session.tsv"
  export RCM_LOGS_DIR="$TMP/logs"
  export RCM_CLAUDE_PROJECTS="$TMP/claude-projects"
  export RCM_SKIP_PRETRUST=1
  export PATH="$TMP/bin:$PATH"
}

teardown() {
  if [ -n "${RCM_TMUX_SOCK:-}" ]; then
    tmux -S "$RCM_TMUX_SOCK" kill-server 2>/dev/null || true
  fi
  rm -rf "$TMP"
  unset RCM_CONFIG RCM_STATE_FILE RCM_LOGS_DIR RCM_CLAUDE_PROJECTS RCM_SKIP_PRETRUST
  unset RCM_DRY_RUN RCM_TMUX RCM_TMUX_SOCK RCM_TMUX_SESSION RCM_LAUNCH_SHELL
  unset RCM_WSL_BACKEND RCM_NO_VIEW RCM_PROC_VERSION RCM_CLAUDE_CONFIG RCM_PGREP
}

# Force WSL detection.
force_wsl() {
  uname() { echo "Linux"; }
  export -f uname
  TMP_PROC="$(mktemp)"
  echo "Linux version 5.10.0-microsoft-standard-WSL2" > "$TMP_PROC"
  export RCM_PROC_VERSION="$TMP_PROC"
}

# WSL + tmux backend: a private tmux server, a stub claude that reports Remote
# Control active and echoes its stdin, and a wt.exe stub that records its argv
# to $TMP/wt.calls (so tests can assert which viewer tabs were requested).
setup_wsl_tmux() {
  force_wsl
  export RCM_WSL_BACKEND=tmux
  export CLAUDE_IN_LOG="$TMP/claude-stdin.log"
  cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
trap 'exit 0' TERM INT
echo "Remote Control active"
while :; do
  if read -t 1 -r line; then printf '%s\n' "$line" >> "$CLAUDE_IN_LOG"; fi
done
STUB
  chmod +x "$TMP/bin/claude"
  export RCM_TMUX_SOCK="$TMP/tmux.sock"
  export RCM_TMUX="tmux -S $RCM_TMUX_SOCK"
  export RCM_TMUX_SESSION="rcmtest"
  export RCM_LAUNCH_SHELL="bash -c"
  export RCM_CLAUDE_CONFIG="$TMP/claude.json"
  cat > "$TMP/bin/wt.exe" <<STUB
#!/usr/bin/env bash
printf '%s ' "\$@" >> "$TMP/wt.calls"
printf '\n' >> "$TMP/wt.calls"
exit 0
STUB
  chmod +x "$TMP/bin/wt.exe"
}

# Pretend nothing is running so `rcm up`'s already-running skip never fires.
stub_pgrep_all_dead() {
  cat > "$TMP/bin/nothing-alive" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
  chmod +x "$TMP/bin/nothing-alive"
  export RCM_PGREP="$TMP/bin/nothing-alive"
}

# --- wt_view_windows (unit) ---

@test "wt_view_windows builds one attach tab per session via rcm-attach.sh" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  export RCM_DRY_RUN=1
  export RCM_TMUX_SESSION="rcm"
  result=$(printf 'clean\t/x/clean\nfeature\t/x/feature\n' | wt_view_windows "Ubuntu")
  [[ "$result" == *'wt.exe new-tab --title "clean"'* ]]
  [[ "$result" == *'new-tab --title "feature"'* ]]
  [[ "$result" == *'wsl.exe -d Ubuntu bash -ilc'* ]]
  [[ "$result" == *"exec '$RCM_ROOT/lib/rcm-attach.sh' 'rcm' 'clean'"* ]]
  [[ "$result" == *"exec '$RCM_ROOT/lib/rcm-attach.sh' 'rcm' 'feature'"* ]]
  # Tabs separated by a literal `\;` for wt.exe, as build_wt_args does.
  [[ "$result" == *' \; '* ]]
}

@test "wt_view_windows omits -d when distro is empty" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  export RCM_DRY_RUN=1
  result=$(printf 'a\t/x\n' | wt_view_windows "")
  [[ "$result" == *'wsl.exe bash -ilc'* ]]
  [[ "$result" != *'wsl.exe -d'* ]]
}

@test "wt_view_windows inner has no bare semicolon and no nested double-quote" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  export RCM_DRY_RUN=1
  result=$(printf 'clean\t/x/clean\n' | wt_view_windows "Ubuntu")
  # Extract the inner bash -ilc "..." payload and check it, like cli.bats does.
  inner=$(echo "$result" | sed -n 's/.*bash -ilc "\([^"]*\)".*/\1/p')
  [ -n "$inner" ]
  [[ "$inner" != *";"* ]]
  [[ "$inner" != *'\"'* ]]
}

@test "wt_view_windows prints nothing for empty input" {
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  export RCM_DRY_RUN=1
  result=$(printf '' | wt_view_windows "Ubuntu")
  [ -z "$result" ]
}

# --- rcm-attach.sh ---

@test "rcm-attach.sh execs a grouped-session attach through tmux" {
  cat > "$TMP/bin/rec-tmux" <<STUB
#!/usr/bin/env bash
printf '%s ' "\$@" >> "$TMP/attach.log"
exit 0
STUB
  chmod +x "$TMP/bin/rec-tmux"
  RCM_TMUX="$TMP/bin/rec-tmux" run bash "$RCM_LIB/rcm-attach.sh" rcmtest clean
  [ "$status" -eq 0 ]
  grep -q 'new-session -t rcmtest' "$TMP/attach.log"
  grep -q 'select-window -t clean' "$TMP/attach.log"
  # A grouped session, not a bare attach.
  ! grep -q 'attach -t' "$TMP/attach.log"
}

@test "rcm-attach.sh requires exactly two args" {
  run bash "$RCM_LIB/rcm-attach.sh" onlyone
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage"* ]]
}

# --- launch_dispatch on the WSL tmux backend ---

@test "launch_dispatch (WSL tmux) creates tmux windows AND opens wt viewer tabs" {
  setup_wsl_tmux
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  printf 'clean\t%s/clean\nfeature\t%s/feature\n' "$TMP" "$TMP" \
    | launch_dispatch "Ubuntu" "" ""
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean* ]]
  [[ "$output" == *feature* ]]
  # wt was invoked to open attach tabs (argv, so quotes are stripped).
  [ -f "$TMP/wt.calls" ]
  grep -q 'new-tab --title clean' "$TMP/wt.calls"
  grep -q 'new-tab --title feature' "$TMP/wt.calls"
  grep -q 'rcm-attach.sh' "$TMP/wt.calls"
}

@test "launch_dispatch (WSL tmux) dry-run prints tmux new-window and wt attach" {
  setup_wsl_tmux
  export RCM_DRY_RUN=1
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  out=$(printf 'clean\t%s/clean\n' "$TMP" | launch_dispatch "Ubuntu" "" "")
  [[ "$out" == *'new-window'*"clean"* ]]
  [[ "$out" == *'wt.exe new-tab --title "clean"'* ]]
  [[ "$out" == *'rcm-attach.sh'* ]]
}

@test "launch_dispatch (WSL tmux) with RCM_NO_VIEW=1 skips the wt viewer tabs" {
  setup_wsl_tmux
  export RCM_NO_VIEW=1
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  printf 'clean\t%s/clean\n' "$TMP" | launch_dispatch "Ubuntu" "" ""
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean* ]]
  # wt.exe never ran.
  [ ! -f "$TMP/wt.calls" ]
}

@test "launch_dispatch on the wt backend still uses launch_tabs (no tmux)" {
  force_wsl
  export RCM_WSL_BACKEND=wt
  export RCM_DRY_RUN=1
  source "$RCM_LIB/platform.sh"
  source "$RCM_LIB/launcher-tmux.sh"
  source "$RCM_LIB/launcher.sh"
  out=$(printf 'clean\t/x/clean\n' | launch_dispatch "Ubuntu" "" "/logs")
  # The wt backend launches claude directly under the tab (rcm-launch-claude.sh),
  # not an attach to a tmux window.
  [[ "$out" == *'rcm-launch-claude.sh'* ]]
  [[ "$out" != *'rcm-attach.sh'* ]]
  [[ "$out" != *'new-window'* ]]
}

# --- rcm up integration on the WSL tmux backend ---

@test "rcm up --no-view (WSL tmux) launches tmux windows but opens no wt tabs" {
  setup_wsl_tmux
  stub_pgrep_all_dead
  run rcm up --no-sync --no-view clean
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean* ]]
  [ ! -f "$TMP/wt.calls" ]
}

@test "rcm up (WSL tmux) opens a wt viewer tab per launched session" {
  setup_wsl_tmux
  stub_pgrep_all_dead
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  grep -q 'new-tab --title clean' "$TMP/wt.calls"
  grep -q 'rcm-attach.sh' "$TMP/wt.calls"
}
