#!/usr/bin/env bats
# PR 3: the tmux-driven commands (send / answer / handover / view, plus the
# restart --resume keystroke path) are unlocked on the WSL tmux backend and
# refused on the wt backend. The tmux mechanics themselves are identical to mac
# (covered in cli.bats); here we prove the gate and the WSL wiring.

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
  export RCM_WRAPPER_DIR="$TMP/wrappers"
  export RCM_RESUME_DIR="$TMP/resume"
  export RCM_SKIP_PRETRUST=1
  export PATH="$TMP/bin:$PATH"
}

teardown() {
  if [ -n "${RCM_TMUX_SOCK:-}" ]; then
    tmux -S "$RCM_TMUX_SOCK" kill-server 2>/dev/null || true
  fi
  rm -rf "$TMP"
  unset RCM_CONFIG RCM_STATE_FILE RCM_LOGS_DIR RCM_CLAUDE_PROJECTS RCM_WRAPPER_DIR
  unset RCM_RESUME_DIR RCM_SKIP_PRETRUST RCM_DRY_RUN RCM_TMUX RCM_TMUX_SOCK
  unset RCM_TMUX_SESSION RCM_LAUNCH_SHELL RCM_WSL_BACKEND RCM_NO_VIEW
  unset RCM_PROC_VERSION RCM_CLAUDE_CONFIG RCM_PGREP RCM_SEND_SETTLE RCM_SEND_CONFIRM
}

force_wsl() {
  uname() { echo "Linux"; }
  export -f uname
  TMP_PROC="$(mktemp)"
  echo "Linux version 5.10.0-microsoft-standard-WSL2" > "$TMP_PROC"
  export RCM_PROC_VERSION="$TMP_PROC"
}

# WSL + tmux backend, no viewer tabs (RCM_NO_VIEW) so tests don't need wt.exe.
setup_wsl_tmux() {
  force_wsl
  export RCM_WSL_BACKEND=tmux
  export RCM_NO_VIEW=1
  export RCM_TMUX_SOCK="$TMP/tmux.sock"
  export RCM_TMUX="tmux -S $RCM_TMUX_SOCK"
  export RCM_TMUX_SESSION="rcmtest"
  export RCM_LAUNCH_SHELL="bash -c"
  export RCM_CLAUDE_CONFIG="$TMP/claude.json"
}

count_windows() {
  tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W' | grep -cx "$1"
}

# A stub claude that draws a 3-option menu and moves its highlight on Down.
stub_claude_menu() {
  cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
trap 'exit 0' TERM INT
cur=1
draw() {
  clear
  for i in 1 2 3; do
    if [ "$i" -eq "$cur" ]; then echo "❯ $i. option $i"; else echo "  $i. option $i"; fi
  done
  echo "Enter to select · ↑/↓ to navigate"
}
draw
while IFS= read -rsn1 k; do
  if [ "$k" = $'\e' ]; then
    read -rsn2 rest
    [ "$rest" = "[B" ] && [ "$cur" -lt 3 ] && cur=$((cur + 1))
    draw
  elif [ -z "$k" ]; then
    clear; echo "SELECTED $cur"
    while :; do read -t 1 -r _ || true; done
  fi
done
STUB
  chmod +x "$TMP/bin/claude"
}

# A stub claude that appends every line it reads to received-<name>.
stub_claude_recorder() {
  cat > "$TMP/bin/claude" <<STUB
#!/usr/bin/env bash
trap 'exit 0' TERM INT
name="\$2"
while IFS= read -r line; do printf '%s\\n' "\$line" >> "$TMP/received-\$name"; done
STUB
  chmod +x "$TMP/bin/claude"
}

# --- gate: refused on the wt backend ---

@test "rcm handover is refused on the wt backend" {
  force_wsl; export RCM_WSL_BACKEND=wt
  run rcm handover clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"tmux backend"* ]]
}

@test "rcm view is refused on the wt backend" {
  force_wsl; export RCM_WSL_BACKEND=wt
  run rcm view clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"tmux backend"* ]]
}

# --- WSL tmux: answer / send work end-to-end ---

# --- migration: wt-launched session (marker, no tmux window) ---

# --- view opens a wt attach tab on WSL tmux ---

@test "rcm view on WSL tmux prints a wt attach tab (dry-run)" {
  setup_wsl_tmux
  tmux -S "$RCM_TMUX_SOCK" new-session -d -s rcmtest -n clean "sleep 30"
  run rcm view --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'wt.exe new-tab --title "clean"'* ]]
  [[ "$output" == *'rcm-attach.sh'* ]]
}

# --- restart --resume is allowed (was mac-only pre-PR1) ---

@test "rcm restart --resume is allowed on the WSL tmux backend" {
  setup_wsl_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  local dir="$RCM_CLAUDE_PROJECTS/$(claude_project_slug "$TMP/clean")"
  mkdir -p "$dir"
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn"}}' \
    > "$dir/aaa-1111.jsonl"
  printf 'clean\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  run rcm restart --dry-run --resume clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"would send /resume aaa-1111"* ]]
}
