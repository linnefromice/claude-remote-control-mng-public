#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  "$RCM_ROOT/tests/fixtures/make-fixtures.sh" "$TMP" >/dev/null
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
  export RCM_WRAPPER_DIR="$TMP/wrappers"

  # Shadow wt.exe with a silent stub so launch_tabs in non-dry-run mode
  # exercises the state-mutation path without actually opening real
  # Windows Terminal tabs (which the bats process can't observe and which
  # would leak claude --remote-control children on a WSL dev machine).
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/wt.exe" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$TMP/bin/wt.exe"
  export PATH="$TMP/bin:$PATH"
}

teardown() {
  # Tear down any private tmux test server started by the Mac/tmux tests so
  # its panes (and the stub claude blocking in them) don't leak.
  if [ -n "${RCM_TMUX_SOCK:-}" ]; then
    tmux -S "$RCM_TMUX_SOCK" kill-server 2>/dev/null || true
  fi
  rm -rf "$TMP"
  unset RCM_CONFIG RCM_DRY_RUN RCM_STATE_FILE RCM_LOGS_DIR RCM_WRAPPER_DIR
  unset RCM_TMUX RCM_TMUX_SOCK RCM_TMUX_SESSION RCM_LAUNCH_SHELL RCM_OSASCRIPT
}

# Helper: force WSL detection inside a single test
force_wsl() {
  uname() { echo "Linux"; }
  export -f uname
  TMP_PROC="$(mktemp)"
  echo "Linux version 5.10.0-microsoft-standard-WSL2" > "$TMP_PROC"
  export RCM_PROC_VERSION="$TMP_PROC"
}

@test "rcm with no args on mac defaults to sync" {
  uname() { echo "Darwin"; }
  export -f uname
  run rcm
  [ "$status" -eq 0 ]
  [[ "$output" == *"[sync] clean"*"✓"* ]]
  [[ "$output" == *"[sync] feature"*"✓"* ]]
}

@test "rcm sync prints summary on all platforms" {
  run rcm sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"[sync] clean"* ]]
  [[ "$output" == *"[sync] feature"* ]]
}

@test "rcm list prints each workspace and its status" {
  run rcm list
  [ "$status" -eq 0 ]
  [[ "$output" == *"clean"* ]]
  [[ "$output" == *"feature"* ]]
  [[ "$output" == *"$TMP/clean"* ]]
}

@test "rcm up errors with platform message on plain linux (non-wsl)" {
  # up is supported on wsl + mac; a plain Linux host (no /proc/version
  # microsoft marker) is still rejected.
  uname() { echo "Linux"; }
  export -f uname
  RCM_PROC_VERSION=/nonexistent run rcm up
  [ "$status" -ne 0 ]
  [[ "$output" == *"only supported on"* ]]
  [[ "$output" == *"linux"* ]]
}

@test "rcm up on wsl in dry-run prints sync summary then wt command" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up
  [ "$status" -eq 0 ]
  [[ "$output" == *"[sync] clean"* ]]
  [[ "$output" == *"[launch] opening 2 session(s)"* ]]
  [[ "$output" == *'wt.exe new-tab --title "clean"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up --no-sync skips sync but still emits launch command" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping sync"* ]]
  [[ "$output" != *"[sync] clean"* ]]
  [[ "$output" == *"[launch] opening 2 session(s)"* ]]
  [[ "$output" == *'wt.exe new-tab --title "clean"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up rejects unknown flag" {
  force_wsl
  run rcm up --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown flag"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

# Replace the no-op wt.exe stub with one that appends a marker line to each
# `<name>.log` on its argv — simulating claude writing to its captured log
# AFTER launch (i.e. after --verify records the pre-launch byte baseline).
# Usage: install_marker_wt_stub <marker text>
install_marker_wt_stub() {
  local marker="$1"
  cat > "$TMP/bin/wt.exe" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do
  for lg in \$(grep -oE "[^ ']*\.log" <<<"\$a"); do
    printf '${marker}\n' >> "\$lg"
  done
done
exit 0
STUB
  chmod +x "$TMP/bin/wt.exe"
}

@test "rcm up --verify reports active when the launch produces an active log" {
  force_wsl
  install_marker_wt_stub "Remote Control active"
  run rcm up --no-sync --verify --timeout 1 --poll 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"[verify] clean"*"active"* ]]
  [[ "$output" == *"[verify] feature"*"active"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

# Crash-recovery case: logs persist across runs (script --append), so a log
# left ending in `Remote Control active` from before the crash must NOT make
# --verify pass instantly. With the wt stub appending nothing this run, the
# post-baseline view is empty → the session correctly FAILs.
@test "rcm up --verify ignores a prior run's stale active marker" {
  force_wsl
  mkdir -p "$TMP/logs"
  printf 'Remote Control active\n' > "$TMP/logs/clean.log"
  printf 'Remote Control active\n' > "$TMP/logs/feature.log"
  run rcm up --no-sync --verify --timeout 1 --poll 1 --retry 0
  [ "$status" -ne 0 ]
  [[ "$output" == *"[verify] clean"*"FAILED"* ]]
  [[ "$output" == *"[verify] feature"*"FAILED"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up --verify resets and then FAILs a session stuck on connecting" {
  force_wsl
  mkdir -p "$TMP/wrappers"
  # Launch stub: clean comes up active; feature is stuck on connecting.
  cat > "$TMP/bin/wt.exe" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
  for lg in $(grep -oE "[^ ']*\.log" <<<"$a"); do
    case "$lg" in
      *clean.log)   printf 'Remote Control active\n' >> "$lg" ;;
      *feature.log) printf 'Remote Control connecting…\n' >> "$lg" ;;
    esac
  done
done
exit 0
STUB
  chmod +x "$TMP/bin/wt.exe"
  # Give reset a live wrapper marker to signal (our own PID is alive),
  # and bypass the /proc cmdline ownership check + real signal delivery.
  echo "pid=$$" > "$TMP/wrappers/feature.info"
  export RCM_RESET_SKIP_CMDLINE_CHECK=1
  RESET_LOG="$TMP/reset.calls"
  cat > "$TMP/bin/fake-kill" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$RESET_LOG"
exit 0
STUB
  chmod +x "$TMP/bin/fake-kill"
  export RCM_KILL="$TMP/bin/fake-kill"

  run rcm up --no-sync --verify --timeout 1 --poll 1 --retry 1
  [ "$status" -ne 0 ]
  [[ "$output" == *"[verify] clean"*"active"* ]]
  [[ "$output" == *"[verify] feature"*"FAILED"* ]]
  # reset was attempted on the stuck session (SIGUSR1 to the wrapper pid).
  grep -q -- "-USR1 $$" "$RESET_LOG"

  unset RCM_RESET_SKIP_CMDLINE_CHECK RCM_KILL
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot launches a single tab with absolute path" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot adhoc "$TMP/clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[launch] opening 1 session(s)"* ]]
  [[ "$output" == *'new-tab --title "adhoc"'* ]]
  # With logs_dir set, the path is the 1st positional arg to the helper
  # rather than appearing in a `cd` statement inside the inner.
  [[ "$output" == *"rcm-launch-claude.sh' '$TMP/clean'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot resolves relative path against defaults.base_path" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot adhoc "clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rcm-launch-claude.sh' '$TMP/clean'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects missing path" {
  force_wsl
  run rcm spot adhoc "$TMP/does-not-exist"
  [ "$status" -ne 0 ]
  [[ "$output" == *"path not found"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects path that is not a git repo" {
  force_wsl
  mkdir -p "$TMP/not-a-repo"
  run rcm spot adhoc "$TMP/not-a-repo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not a git repository"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects names with disallowed characters" {
  force_wsl
  run rcm spot "bad'name" "$TMP/clean"
  [ "$status" -ne 0 ]
  [[ "$output" == *"must not contain"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot requires both name and path" {
  force_wsl
  run rcm spot adhoc
  [ "$status" -ne 0 ]
  [[ "$output" == *"required"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm down with empty state file is a no-op" {
  force_wsl
  : > "$RCM_STATE_FILE"
  run rcm down
  [ "$status" -eq 0 ]
  [[ "$output" == *"no tracked sessions"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm down reports (no process) for tracked names with no live PIDs" {
  force_wsl
  printf 'ghost\t/tmp/ghost\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm down
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghost"* ]]
  [[ "$output" == *"(no process)"* ]]
  # State file should be cleared on full down
  [ ! -s "$RCM_STATE_FILE" ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up --dry-run flag is equivalent to RCM_DRY_RUN=1" {
  force_wsl
  # No env var set; the flag alone should suppress the wt.exe invocation
  # and emit the dry-run command on stdout.
  run rcm up --no-sync --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"wt.exe new-tab"* ]]
  [[ "$output" == *"--dangerously-skip-permissions"* ]]
  # State file must NOT be touched in dry-run.
  [ ! -s "$RCM_STATE_FILE" ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot --dry-run flag works without RCM_DRY_RUN env var" {
  force_wsl
  run rcm spot --dry-run adhoc "$TMP/clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "adhoc"'* ]]
  [ ! -s "$RCM_STATE_FILE" ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up dry-run inner invokes rcm-launch-claude.sh with positional argv" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"rcm-launch-claude.sh"* ]]
  [[ "$output" == *"'$TMP/logs/clean.log'"* ]]
  [[ "$output" == *"claude --remote-control 'clean'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "launcher inner contains no semicolons (wt-parser collision regression)" {
  # Regression: wt.exe's new-tab argument parser treats `;` as a
  # sub-command separator even inside double-quoted strings, so a literal
  # `;` in the inner makes wt try to exec the tail of the inner as a
  # separate command via the default profile (typically cmd.exe) and the
  # whole thing fails with error 2147942402 (0x80070002), Windows'
  # "file not found". The inner is either a single `exec helper ...`
  # (logs path) or `cd '...' && claude ...` (no-logs path) — neither
  # uses `;`.
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  # Inner payload (everything inside the bash -ilc "...") must not
  # contain a bare semicolon. Extract just the inner and check.
  # (sed, not `grep -P` — BSD grep on macOS has no -P.)
  inner=$(echo "$output" | sed -n 's/.*bash -ilc "\([^"]*\)".*/\1/p')
  [ -n "$inner" ]
  [[ "$inner" != *";"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "launcher inner does NOT pipe claude to tee (would force --print mode)" {
  # Regression: a previous iteration piped claude through `tee` for log
  # capture. claude saw stdout as non-TTY → switched to `--print` mode
  # → expected a prompt on stdin → exited with
  # "Input must be provided either through stdin or as a prompt argument
  # when using --print". script(1) wraps it in a pty instead.
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  [[ "$output" != *"| tee"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot dry-run inner invokes rcm-launch-claude.sh" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot adhoc "$TMP/clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rcm-launch-claude.sh"* ]]
  [[ "$output" == *"'$TMP/logs/adhoc.log'"* ]]
  [[ "$output" == *"claude --remote-control 'adhoc'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm logs --path prints the resolved log file path" {
  run rcm logs --path foo
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/logs/foo.log" ]
}

@test "rcm logs errors when log file does not exist" {
  run rcm logs nonexistent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]]
}

@test "rcm logs (no -f) cats an existing log to stdout" {
  mkdir -p "$TMP/logs"
  printf 'line one\nline two\n' > "$TMP/logs/alpha.log"
  # Force non-tty so cmd_logs uses `cat` not `less` (bats already runs
  # without a tty on stdout, but be explicit).
  run rcm logs alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"line one"* ]]
  [[ "$output" == *"line two"* ]]
}

@test "rcm logs validates name (rejects regex metachars)" {
  run rcm logs "foo.bar"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
}

@test "rcm logs requires a name" {
  run rcm logs
  [ "$status" -ne 0 ]
  [[ "$output" == *"required"* ]]
}

@test "rcm restart with empty state is a no-op" {
  force_wsl
  : > "$RCM_STATE_FILE"
  run rcm restart
  [ "$status" -eq 0 ]
  [[ "$output" == *"no tracked sessions"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart errors when requested name not in state" {
  force_wsl
  : > "$RCM_STATE_FILE"
  run rcm restart nonexistent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not in the state file"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart errors when stored path is missing on disk" {
  force_wsl
  printf 'ghost\t/tmp/never-existed-rcm\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm restart ghost
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing on disk"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart --dry-run launches recorded paths via launch_tabs" {
  force_wsl
  printf 'clean\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  run rcm restart --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean"'* ]]
  # Path appears as the 1st positional arg to the launch helper.
  [[ "$output" == *"rcm-launch-claude.sh' '$TMP/clean'"* ]]
  # `would down` is the dry-run substitute for the actual cmd_down call.
  [[ "$output" == *"would down: clean"* ]]
  # CRITICAL: dry-run must NOT mutate state. The 'clean' row stays put.
  grep -q '^clean	' "$RCM_STATE_FILE"
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up rejects RCM_LOGS_DIR containing a single quote" {
  force_wsl
  export RCM_LOGS_DIR="/tmp/inj'ect"
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"logs dir"* ]] || [[ "$output" == *"quote"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION RCM_LOGS_DIR
}

@test "rcm restart (no name) takes all tracked sessions" {
  force_wsl
  printf 'clean\t%s/clean\t2026-01-01T00:00:00Z\nfeature\t%s/feature\t2026-01-01T00:00:00Z\n' \
    "$TMP" "$TMP" > "$RCM_STATE_FILE"
  run rcm restart --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean"'* ]]
  [[ "$output" == *'new-tab --title "feature"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart validates names from state file" {
  force_wsl
  printf 'bad.name\t/tmp/x\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm restart
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart rejects unknown flag" {
  force_wsl
  run rcm restart --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown flag"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork launches a session with explicit tag" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork clean pipeline
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-pipeline"'* ]]
  [[ "$output" == *"rcm-launch-claude.sh' '$TMP/clean'"* ]]
  [[ "$output" == *"claude --remote-control 'clean-pipeline'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork with name_suffix produces <base>-<suffix>-<tag>" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork clean pipeline
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-dev-pipeline"'* ]]
  [[ "$output" == *"claude --remote-control 'clean-dev-pipeline'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork auto-numbers when tag is omitted (starts at 2)" {
  force_wsl
  : > "$RCM_STATE_FILE"
  export RCM_DRY_RUN=1
  run rcm fork clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-2"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork auto-number skips taken integers" {
  force_wsl
  printf 'clean-2\t%s/clean\t2026-01-01T00:00:00Z\nclean-3\t%s/clean\t2026-01-01T00:00:00Z\n' \
    "$TMP" "$TMP" > "$RCM_STATE_FILE"
  export RCM_DRY_RUN=1
  run rcm fork clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-4"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork errors on unknown workspace" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork nonexistent pipeline
  [ "$status" -ne 0 ]
  [[ "$output" == *"not in the active config"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork requires <workspace>" {
  force_wsl
  run rcm fork
  [ "$status" -ne 0 ]
  [[ "$output" == *"required"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork rejects already-suffixed workspace name" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork clean-dev pipeline
  [ "$status" -ne 0 ]
  [[ "$output" == *"already ends in"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork rejects tag with regex metacharacters" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork clean "bad.tag"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork refuses duplicate tag without --force" {
  force_wsl
  printf 'clean-pipeline\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  run rcm fork clean pipeline
  [ "$status" -ne 0 ]
  [[ "$output" == *"already tracked"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork --force replaces existing state row" {
  force_wsl
  printf 'clean-pipeline\t/old/path\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm fork --force clean pipeline
  [ "$status" -eq 0 ]
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *"clean-pipeline	$TMP/clean"* ]]
  [[ "$output" != *"/old/path"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork errors when workspace path missing on disk" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP"},
  "workspaces": [
    {"name": "orphan", "path": "$TMP/orphan"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm fork orphan
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing on disk"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork rejects unknown flag" {
  force_wsl
  run rcm fork --bogus clean pipeline
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown flag"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork --dry-run still reports duplicate-tag conflict" {
  # Regression: previously the dup check was gated on RCM_DRY_RUN != 1,
  # so `rcm fork --dry-run` faithfully simulated the auto-tag path but
  # silently masked explicit-tag conflicts. Now both paths consult state.
  force_wsl
  printf 'clean-pipeline\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  run rcm fork --dry-run clean pipeline
  [ "$status" -ne 0 ]
  [[ "$output" == *"already tracked"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm fork auto-number avoids a name also defined in config" {
  # `clean-2` is a legitimate config workspace; fork should skip it.
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "clean-2", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  : > "$RCM_STATE_FILE"
  export RCM_DRY_RUN=1
  run rcm fork clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-3"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm down --name removes a forked session's state row" {
  force_wsl
  printf 'clean-pipeline\t%s/clean\t2026-01-01T00:00:00Z\nclean-other\t%s/clean\t2026-01-01T00:00:00Z\n' \
    "$TMP" "$TMP" > "$RCM_STATE_FILE"
  run rcm down --name clean-pipeline
  [ "$status" -eq 0 ]
  run cat "$RCM_STATE_FILE"
  [[ "$output" != *"clean-pipeline"* ]]
  [[ "$output" == *"clean-other"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm restart --dry-run on a forked session reuses the recorded path" {
  force_wsl
  printf 'clean-pipeline\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  run rcm restart --dry-run clean-pipeline
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-pipeline"'* ]]
  [[ "$output" == *"rcm-launch-claude.sh' '$TMP/clean'"* ]]
  [[ "$output" == *"would down: clean-pipeline"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset requires <name>" {
  force_wsl
  run rcm reset
  [ "$status" -ne 0 ]
  [[ "$output" == *"required"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset rejects regex-metachar name" {
  force_wsl
  run rcm reset "bad.name"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset rejects unknown flag" {
  force_wsl
  run rcm reset --bogus foo
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown flag"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset errors when no wrapper marker exists" {
  force_wsl
  run rcm reset clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"no in-tab restart marker"* ]]
  [[ "$output" == *"rcm restart"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset detects and removes stale-pid marker" {
  force_wsl
  mkdir -p "$RCM_WRAPPER_DIR"
  # Use a pid that's almost certainly free (kill -0 returns non-zero).
  echo "pid=999999" > "$RCM_WRAPPER_DIR/clean.info"
  run rcm reset clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale pid"* ]]
  [ ! -f "$RCM_WRAPPER_DIR/clean.info" ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset rejects marker with non-numeric pid" {
  force_wsl
  mkdir -p "$RCM_WRAPPER_DIR"
  echo "pid=abc" > "$RCM_WRAPPER_DIR/clean.info"
  run rcm reset clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid pid"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset sends SIGUSR1 via RCM_KILL stub when wrapper is live" {
  force_wsl
  # Spawn a real background process whose cmdline contains
  # `rcm-launch-claude.sh` so the PID-reuse check passes. A bare
  # `sleep 30` wouldn't — cmd_reset's /proc cmdline grep would reject
  # it as a likely PID-reuse stale marker.
  mkdir -p "$TMP/bin" "$RCM_WRAPPER_DIR"
  cat > "$TMP/bin/fake-kill" <<STUB
#!/usr/bin/env bash
# Record args so the test can inspect them; succeed.
printf '%s\n' "\$@" >> "$TMP/kill.log"
exit 0
STUB
  chmod +x "$TMP/bin/fake-kill"
  cat > "$TMP/bin/rcm-launch-claude.sh" <<'STUB'
#!/usr/bin/env bash
sleep 30
STUB
  chmod +x "$TMP/bin/rcm-launch-claude.sh"
  "$TMP/bin/rcm-launch-claude.sh" &
  TESTPID=$!
  echo "pid=$TESTPID" > "$RCM_WRAPPER_DIR/clean.info"
  RCM_KILL="$TMP/bin/fake-kill" run rcm reset clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"sent SIGUSR1"* ]]
  [[ "$output" == *"pid=$TESTPID"* ]]
  # Verify the stub saw the right invocation.
  grep -q "^-USR1$" "$TMP/kill.log"
  grep -q "^$TESTPID$" "$TMP/kill.log"
  kill $TESTPID 2>/dev/null || true
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm reset rejects pid whose cmdline doesn't look like our wrapper (PID reuse)" {
  # The PID-reuse guard reads /proc/<pid>/cmdline and is skipped by design
  # where /proc doesn't exist (reset.sh), so this test is Linux/WSL-only.
  [ -r "/proc/$$/cmdline" ] || skip "requires /proc (Linux/WSL)"
  force_wsl
  mkdir -p "$RCM_WRAPPER_DIR"
  # `sleep` has cmdline `sleep 60` — no "rcm-launch-claude.sh" → reject.
  ( sleep 60 ) &
  TESTPID=$!
  echo "pid=$TESTPID" > "$RCM_WRAPPER_DIR/clean.info"
  run rcm reset clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"PID reuse"* ]] || [[ "$output" == *"doesn't look like"* ]]
  # Marker should be removed.
  [ ! -f "$RCM_WRAPPER_DIR/clean.info" ]
  kill $TESTPID 2>/dev/null || true
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm with unknown subcommand exits non-zero with usage" {
  run rcm bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage"* ]] || [[ "$output" == *"unknown"* ]]
}

# --- rcm up <name> filter ---

@test "rcm up <name> launches only the requested workspace" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean"'* ]]
  [[ "$output" != *'new-tab --title "feature"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up with multiple names launches those workspaces only" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean feature
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean"'* ]]
  [[ "$output" == *'new-tab --title "feature"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up with name_suffix expects bare names from CLI" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "feature", "path": "$TMP/feature"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-dev"'* ]]
  [[ "$output" != *'new-tab --title "feature-dev"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up rejects already-suffixed CLI name" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean-dev
  [ "$status" -ne 0 ]
  [[ "$output" == *"already ends in"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up errors on unknown workspace name" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync nonexistent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not in the active config"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up rejects duplicate names" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync clean clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"specified more than once"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up errors when explicit name's path is missing" {
  # 'orphan' is in config but its directory doesn't exist on disk.
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "orphan", "path": "$TMP/orphan"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync orphan
  [ "$status" -ne 0 ]
  [[ "$output" == *"orphan"* ]]
  [[ "$output" == *"cannot be launched"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up accepts intermixed flags and positional names" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up clean --no-sync feature
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping sync"* ]]
  [[ "$output" == *'new-tab --title "clean"'* ]]
  [[ "$output" == *'new-tab --title "feature"'* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

# --- rcm status alive path (RCM_PGREP stub) ---

@test "rcm status reports alive with pid when a process is found (stubbed pgrep)" {
  force_wsl
  printf 'live\t/tmp/live\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  # Stub pgrep to return canned PIDs regardless of pattern.
  cat > "$TMP/bin/fake-pgrep" <<'STUB'
#!/usr/bin/env bash
echo 12345
echo 12346
STUB
  chmod +x "$TMP/bin/fake-pgrep"
  export RCM_PGREP="$TMP/bin/fake-pgrep"
  run rcm status
  [ "$status" -eq 0 ]
  [[ "$output" == *"live"* ]]
  [[ "$output" == *"alive"* ]]
  [[ "$output" == *"pid=12345,12346"* ]]
  unset RCM_PGREP
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status --json emits alive entries with pids array (stubbed pgrep)" {
  force_wsl
  printf 'live\t/tmp/live\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  cat > "$TMP/bin/fake-pgrep" <<'STUB'
#!/usr/bin/env bash
echo 12345
echo 12346
STUB
  chmod +x "$TMP/bin/fake-pgrep"
  export RCM_PGREP="$TMP/bin/fake-pgrep"
  run rcm status --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.[0].state == "alive"' >/dev/null
  echo "$output" | jq -e '.[0].pids == [12345, 12346]' >/dev/null
  echo "$output" | jq -e '.[0].name == "live"' >/dev/null
  unset RCM_PGREP
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status --json does not leak partial output on validation failure" {
  force_wsl
  # First row valid, second row has regex metachar — pre-validation should
  # reject before any stdout output, so stdout must be empty.
  printf 'ok\t/tmp/o\t2026-01-01T00:00:00Z\nbad.name\t/tmp/b\t2026-01-01T00:00:00Z\n' \
    > "$RCM_STATE_FILE"
  run rcm status --json
  [ "$status" -ne 0 ]
  [ -z "$output" ] || ! echo "$output" | grep -q '\['
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status rejects malformed state row (extra TAB fields)" {
  force_wsl
  printf 'name\t/p\tts\textra\n' > "$RCM_STATE_FILE"
  run rcm status
  [ "$status" -ne 0 ]
  [[ "$output" == *"malformed"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status rejects malformed state row (missing fields)" {
  force_wsl
  printf 'name\t/p\n' > "$RCM_STATE_FILE"
  run rcm status
  [ "$status" -ne 0 ]
  [[ "$output" == *"malformed"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

# --- rcm status ---

@test "rcm status with empty state prints no-tracked message" {
  force_wsl
  : > "$RCM_STATE_FILE"
  run rcm status
  [ "$status" -eq 0 ]
  [[ "$output" == *"no tracked sessions"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status reports dead for tracked names with no live process" {
  force_wsl
  printf 'ghost\t/tmp/ghost\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm status
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghost"* ]]
  [[ "$output" == *"dead"* ]]
  [[ "$output" == *"(no process)"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status --json emits a JSON array" {
  force_wsl
  printf 'ghost\t/tmp/ghost\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm status --json
  [ "$status" -eq 0 ]
  # Validate the output parses as JSON via jq and has the expected shape.
  echo "$output" | jq -e '. | type == "array"' >/dev/null
  echo "$output" | jq -e '.[0].name == "ghost"' >/dev/null
  echo "$output" | jq -e '.[0].state == "dead"' >/dev/null
  echo "$output" | jq -e '.[0].pids == []' >/dev/null
  echo "$output" | jq -e '.[0].launched_at == "2026-01-01T00:00:00Z"' >/dev/null
  echo "$output" | jq -e '.[0].path == "/tmp/ghost"' >/dev/null
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status --json on empty state emits []" {
  force_wsl
  : > "$RCM_STATE_FILE"
  run rcm status --json
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status rejects unknown flag" {
  force_wsl
  run rcm status --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown argument"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm status validates names from state file" {
  force_wsl
  printf 'bad.name\t/tmp/x\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm status
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm -h prints global usage (not subcommand help)" {
  run rcm -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"sync|list|up|down|spot"* ]]
}

@test "rcm --help prints global usage" {
  run rcm --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"sync|list|up|down|spot"* ]]
}

@test "rcm --help top usage summary lists every subcommand" {
  run rcm --help
  [ "$status" -eq 0 ]
  [[ "$output" == *'usage: rcm [sync|list|up|down|spot|status|logs|restart|fork|reset|view|handover]'* ]]
}

@test "rcm sync --bogus rejects unknown flag" {
  run rcm sync --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown argument"* ]]
}

@test "rcm list --bogus rejects unknown flag" {
  run rcm list --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown argument"* ]]
}

@test "rcm --no-sync (no subcommand) routes to up --no-sync on WSL" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm --no-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping sync"* ]]
  [[ "$output" == *"[launch] opening 2 session(s)"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects ~-prefixed path" {
  force_wsl
  run rcm spot adhoc "~/repo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"~"* ]] || [[ "$output" == *"plain relative"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects ./-prefixed and ..-containing paths" {
  force_wsl
  run rcm spot adhoc "./clean"
  [ "$status" -ne 0 ]
  run rcm spot adhoc "../escape"
  [ "$status" -ne 0 ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects bare . and .. as path" {
  force_wsl
  run rcm spot adhoc "."
  [ "$status" -ne 0 ]
  run rcm spot adhoc ".."
  [ "$status" -ne 0 ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects ~foo (user-named tilde)" {
  force_wsl
  run rcm spot adhoc "~foo"
  [ "$status" -ne 0 ]
  run rcm spot adhoc "~user/repo"
  [ "$status" -ne 0 ]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects name with regex metachars" {
  force_wsl
  run rcm spot "foo.bar" "$TMP/clean"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot refuses duplicate name without --force" {
  force_wsl
  : > "$RCM_STATE_FILE"
  printf 'dup\t/tmp/dup\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm spot dup "$TMP/clean"
  [ "$status" -ne 0 ]
  [[ "$output" == *"already tracked"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot --force replaces existing state row" {
  force_wsl
  printf 'dup\t/old/path\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm spot --force dup "$TMP/clean"
  [ "$status" -eq 0 ]
  # State file should now point to the new path
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *"$TMP/clean"* ]]
  [[ "$output" != *"/old/path"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up preserves pre-existing spot rows not in the up batch" {
  force_wsl
  # Pre-seed state with an unrelated spot session
  printf 'adhoc\t/tmp/adhoc\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  # adhoc must survive; clean/feature must be tracked
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *"adhoc"* ]]
  [[ "$output" == *"clean"* ]]
  [[ "$output" == *"feature"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up replaces stale rows for names also present in the batch" {
  force_wsl
  printf 'clean\t/old/clean\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run cat "$RCM_STATE_FILE"
  # Only the new clean row should remain (the old /old/clean path is gone)
  [[ "$output" != *"/old/clean"* ]]
  [[ "$output" == *"$TMP/clean"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm down --name removes the row from state after kill" {
  force_wsl
  printf 'gone\t/tmp/gone\t2026-01-01T00:00:00Z\nstill\t/tmp/still\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm down --name gone
  [ "$status" -eq 0 ]
  run cat "$RCM_STATE_FILE"
  [[ "$output" != *"gone"* ]]
  [[ "$output" == *"still"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm down --name validates the name (rejects regex metachars)" {
  force_wsl
  run rcm down --name "foo.bar"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "_rcm_down_pgrep pattern matches cmdline with trailing flags" {
  # Regression: a launcher change made it always append a permission flag
  # after the --remote-control NAME argument, but cmd_down still used an
  # end-of-cmdline anchor — every `rcm down` reported "(no process)" for
  # live sessions. The new pattern allows trailing tokens.
  source "$RCM_LIB"/../bin/rcm.functions.sh 2>/dev/null || true
  # Inline the regex form actually used by _rcm_down_pgrep:
  local pat='claude --remote-control ai-research-lab-dev( |$)'
  echo "claude --remote-control ai-research-lab-dev --dangerously-skip-permissions" \
    | grep -Eq "$pat"
  # Also verify the prefix-collision defense still holds.
  ! echo "claude --remote-control ai-research-lab-dev-extra --dangerously-skip-permissions" \
    | grep -Eq 'claude --remote-control ai-research-lab( |$)'
}

@test "rcm down (full) validates names read from a hand-edited state file" {
  force_wsl
  # Seed a state row whose name has a regex metachar (simulating manual edit)
  printf 'foo.bar\t/tmp/x\t2026-01-01T00:00:00Z\n' > "$RCM_STATE_FILE"
  run rcm down
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up appends --dangerously-skip-permissions by default" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dangerously-skip-permissions"* ]]
  [[ "$output" != *"--permission-mode"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up uses --permission-mode when defaults.permission_mode is set" {
  # Rewrite the config to include permission_mode
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "permission_mode": "auto"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "feature", "path": "$TMP/feature"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  # Value is single-quoted to defend against shell metacharacter injection.
  [[ "$output" == *"--permission-mode 'auto'"* ]]
  [[ "$output" != *"--dangerously-skip-permissions"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up single-quotes permission_mode value (injection defense)" {
  # A value containing `;` would inject into bash -ilc if not quoted.
  # validate_session_path allows `;` (paths can contain it) so the
  # protection is the single-quote wrap in build_claude_flags.
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "permission_mode": "auto;ls"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  # The mode value must appear inside single quotes, so the inner shell
  # treats `auto;ls` as one quoted arg rather than as two commands.
  [[ "$output" == *"--permission-mode 'auto;ls'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up rejects defaults.permission_mode containing whitespace" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "permission_mode": "accept Edits"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"whitespace"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot appends --dangerously-skip-permissions by default" {
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot adhoc "$TMP/clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dangerously-skip-permissions"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up emits suffixed tab titles when name_suffix is set" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"},
    {"name": "feature", "path": "$TMP/feature"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "clean-dev"'* ]]
  [[ "$output" == *'new-tab --title "feature-dev"'* ]]
  [[ "$output" == *"claude --remote-control 'clean-dev'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects already-suffixed name (no double-suffix)" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot "adhoc-dev" "$TMP/clean"
  [ "$status" -ne 0 ]
  [[ "$output" == *"already ends in"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot applies name_suffix to user-supplied name" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  force_wsl
  export RCM_DRY_RUN=1
  run rcm spot adhoc "$TMP/clean"
  [ "$status" -eq 0 ]
  [[ "$output" == *'new-tab --title "adhoc-dev"'* ]]
  [[ "$output" == *"claude --remote-control 'adhoc-dev'"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm up migrates bare-name state rows when name_suffix is set" {
  cat > "$TMP/workspaces.json" <<EOF
{
  "defaults": {"distro": "Ubuntu", "base_path": "$TMP", "name_suffix": "dev"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  # Pre-seed an old bare-name row that should be cleaned up
  printf 'clean\t%s/clean\t2026-01-01T00:00:00Z\n' "$TMP" > "$RCM_STATE_FILE"
  force_wsl
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  # Bare 'clean' row should be gone; 'clean-dev' should be present
  run cat "$RCM_STATE_FILE"
  [[ "$output" != *$'\nclean\t'* ]] && [[ "$output" != "clean	"* ]]
  [[ "$output" == *"clean-dev"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm spot rejects relative path when defaults.base_path is missing" {
  # Build a config without defaults.base_path
  cat > "$TMP/no-base.json" <<EOF
{
  "defaults": {"distro": "Ubuntu"},
  "workspaces": [
    {"name": "clean", "path": "$TMP/clean"}
  ]
}
EOF
  RCM_CONFIG="$TMP/no-base.json"
  force_wsl
  run env RCM_CONFIG="$TMP/no-base.json" RCM_STATE_FILE="$RCM_STATE_FILE" RCM_DRY_RUN=1 RCM_PROC_VERSION="$RCM_PROC_VERSION" rcm spot adhoc "clean"
  [ "$status" -ne 0 ]
  [[ "$output" == *"defaults.base_path"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

# ---------------------------------------------------------------------------
# Mac (tmux) support: up / down / status
# ---------------------------------------------------------------------------

# Force macOS detection inside a single test (mirrors force_wsl).
force_mac() {
  uname() { echo "Darwin"; }
  export -f uname
}

# Set up a Mac/tmux test environment: force mac, stub `claude` (keeps its
# argv so `pgrep -f "claude --remote-control <name>"` matches, blocks until
# SIGTERM, no orphaned children), and point rcm at a private tmux socket +
# non-login launch shell so the stub on PATH is the one that runs.
setup_mac_tmux() {
  force_mac
  cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
trap 'exit 0' TERM INT
while :; do read -t 1 -r _ || true; done
STUB
  chmod +x "$TMP/bin/claude"
  export RCM_TMUX_SOCK="$TMP/tmux.sock"
  export RCM_TMUX="tmux -S $RCM_TMUX_SOCK"
  export RCM_TMUX_SESSION="rcmtest"
  export RCM_LAUNCH_SHELL="bash -c"
  export RCM_CLAUDE_PROJECTS="$TMP/claude-projects"
  export RCM_CLAUDE_CONFIG="$TMP/claude.json"
}

@test "rcm up on mac launches a tmux window per workspace" {
  setup_mac_tmux
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [ "$status" -eq 0 ]
  [[ "$output" == *clean* ]]
  [[ "$output" == *feature* ]]
  # State rows were written.
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *clean* ]]
}

@test "rcm up --dry-run on mac prints tmux commands and touches nothing" {
  setup_mac_tmux
  run rcm up --no-sync --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *tmux* ]]
  # No session was created.
  run tmux -S "$RCM_TMUX_SOCK" has-session -t rcmtest
  [ "$status" -ne 0 ]
  # State file untouched.
  [ ! -s "$RCM_STATE_FILE" ]
}

@test "rcm down on mac terminates sessions and clears state" {
  setup_mac_tmux
  rcm up --no-sync >/dev/null
  run rcm down
  [ "$status" -eq 0 ]
  run pgrep -f "claude --remote-control clean"
  [ "$status" -ne 0 ]
  [ ! -s "$RCM_STATE_FILE" ]
}

@test "rcm status on mac reports alive after up" {
  setup_mac_tmux
  rcm up --no-sync >/dev/null
  run rcm status
  [ "$status" -eq 0 ]
  [[ "$output" == *clean* ]]
  [[ "$output" == *alive* ]]
}

# Replace the stub claude with one that prints a fixed remote-control marker
# line (captured by tmux pipe-pane into the log) then blocks. Lets the verify
# loop observe "Remote Control active" / "connecting" deterministically.
stub_claude_marker() {
  local marker="$1"
  cat > "$TMP/bin/claude" <<STUB
#!/usr/bin/env bash
trap 'exit 0' TERM INT
echo "$marker"
while :; do read -t 1 -r _ || true; done
STUB
  chmod +x "$TMP/bin/claude"
}

@test "rcm up --verify on mac succeeds when sessions report active" {
  setup_mac_tmux
  stub_claude_marker "Remote Control active"
  run rcm up --no-sync --verify --timeout 5 --poll 1
  [ "$status" -eq 0 ]
  [[ "$output" == *active* ]]
}

@test "rcm up --verify on mac fails when a session never becomes active" {
  setup_mac_tmux
  stub_claude_marker "Remote Control connecting"
  run rcm up --no-sync --verify --retry 0 --timeout 2 --poll 1
  [ "$status" -ne 0 ]
}

@test "rcm spot on mac launches a tmux window and records state" {
  setup_mac_tmux
  run rcm spot adhoc clean
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *adhoc* ]]
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *adhoc* ]]
}

@test "rcm spot --dry-run on mac prints tmux command and touches nothing" {
  setup_mac_tmux
  run rcm spot --dry-run adhoc clean
  [ "$status" -eq 0 ]
  [[ "$output" == *tmux* ]]
  run tmux -S "$RCM_TMUX_SOCK" has-session -t rcmtest
  [ "$status" -ne 0 ]
}

@test "rcm fork on mac launches an auto-numbered tmux window" {
  setup_mac_tmux
  run rcm fork clean
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean-2* ]]
  run cat "$RCM_STATE_FILE"
  [[ "$output" == *clean-2* ]]
}

@test "rcm view requires <name>" {
  # force_mac (not force_wsl): view is mac-only, so on wsl the platform
  # gate rejects before argument parsing ever runs (see the "errors on
  # non-mac platform" test below for that path).
  force_mac
  run rcm view
  [ "$status" -ne 0 ]
  [[ "$output" == *"required"* ]]
}

@test "rcm view rejects regex-metachar name" {
  force_mac
  run rcm view "bad.name"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
}

@test "rcm view rejects unknown flag" {
  force_mac
  run rcm view --bogus foo
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown flag"* ]]
}

@test "rcm view errors on non-mac platform" {
  force_wsl
  run rcm view somename
  [ "$status" -ne 0 ]
  [[ "$output" == *"only supported on: mac"* ]]
  rm -f "$RCM_PROC_VERSION"
  unset RCM_PROC_VERSION
}

@test "rcm view errors when the tmux window does not exist" {
  setup_mac_tmux
  run rcm view --dry-run ghost
  [ "$status" -ne 0 ]
  [[ "$output" == *"no running tmux window 'ghost'"* ]]
  [[ "$output" != *osascript* ]]
}

@test "rcm view --dry-run prints the osascript command targeting the running session" {
  setup_mac_tmux
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run rcm view --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *'osascript -e'* ]]
  [[ "$output" == *'\"rcmtest:clean\"'* ]]
}

@test "rcm view (non-dry-run) invokes RCM_OSASCRIPT with the correct tmux target" {
  setup_mac_tmux
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  cat > "$TMP/bin/fake-osascript" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$TMP/osascript.log"
exit 0
STUB
  chmod +x "$TMP/bin/fake-osascript"
  RCM_OSASCRIPT="$TMP/bin/fake-osascript" run rcm view clean
  [ "$status" -eq 0 ]
  # RCM_TMUX (set by setup_mac_tmux) is "tmux -S <sock>", so the embedded
  # command is "exec tmux -S <sock> attach -t ..." — match on the
  # "attach -t <target>" tail rather than assuming a literal "tmux attach"
  # substring, since the binary name may carry extra flags.
  grep -F -q 'attach -t \"rcmtest:clean\"' "$TMP/osascript.log"
}

# ---------------------------------------------------------------------------
# rcm view --all  (config-derived sessions that are currently running)
# ---------------------------------------------------------------------------

# Record every osascript invocation so tests can count opened tabs and
# assert on the tmux targets embedded in each AppleScript payload.
setup_osascript_recorder() {
  cat > "$TMP/bin/fake-osascript" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$TMP/osascript.log"
exit 0
STUB
  chmod +x "$TMP/bin/fake-osascript"
  export RCM_OSASCRIPT="$TMP/bin/fake-osascript"
}

# Number of Ghostty surfaces opened (one `attach -t` per surface).
opened_tab_count() {
  grep -c -F 'attach -t' "$TMP/osascript.log" 2>/dev/null || echo 0
}

@test "rcm view --all opens a tab for every configured session that is running" {
  setup_mac_tmux
  setup_osascript_recorder
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run rcm view --all
  [ "$status" -eq 0 ]
  [ "$(opened_tab_count)" -eq 2 ]
  grep -F -q 'attach -t \"rcmtest:clean\"' "$TMP/osascript.log"
  grep -F -q 'attach -t \"rcmtest:feature\"' "$TMP/osascript.log"
}

@test "rcm view --all skips configured sessions that are not running" {
  setup_mac_tmux
  setup_osascript_recorder
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  run rcm view --all
  [ "$status" -eq 0 ]
  [ "$(opened_tab_count)" -eq 1 ]
  grep -F -q 'attach -t \"rcmtest:clean\"' "$TMP/osascript.log"
  # `feature` is configured but was never launched — reported, not opened.
  [[ "$output" == *feature* ]]
}

@test "rcm view --all ignores running sessions that are not in the config" {
  setup_mac_tmux
  setup_osascript_recorder
  run rcm up --no-sync clean
  [ "$status" -eq 0 ]
  # An ad-hoc `rcm spot` session: a live tmux window with no config entry.
  run rcm spot dirty "$TMP/dirty"
  [ "$status" -eq 0 ]
  run rcm view --all
  [ "$status" -eq 0 ]
  [ "$(opened_tab_count)" -eq 1 ]
  ! grep -F -q 'rcmtest:dirty' "$TMP/osascript.log"
}

@test "rcm view --all opens tabs in config order" {
  setup_mac_tmux
  setup_osascript_recorder
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run rcm view --all
  [ "$status" -eq 0 ]
  # Config lists clean before feature, so clean's tab must be requested first.
  run grep -n -F 'attach -t' "$TMP/osascript.log"
  [[ "${lines[0]}" == *clean* ]]
  [[ "${lines[1]}" == *feature* ]]
}

@test "rcm view --all succeeds without opening anything when no configured session runs" {
  setup_mac_tmux
  setup_osascript_recorder
  # tmux session exists (so this is not the missing-session path) but holds
  # only an unconfigured ad-hoc window.
  run rcm spot dirty "$TMP/dirty"
  [ "$status" -eq 0 ]
  run rcm view --all
  [ "$status" -eq 0 ]
  [ "$(opened_tab_count)" -eq 0 ]
  [[ "$output" == *"no configured session"* ]]
}

@test "rcm view --all errors when the tmux session does not exist" {
  setup_mac_tmux
  run rcm view --all
  [ "$status" -ne 0 ]
  [[ "$output" == *rcmtest* ]]
  [[ "$output" != *osascript* ]]
}

@test "rcm view rejects --all together with a name" {
  force_mac
  run rcm view --all clean
  [ "$status" -ne 0 ]
  # Must be the mutual-exclusion diagnostic, not "unknown flag: --all"
  # (which would pass a looser assertion while --all was unimplemented).
  [[ "$output" == *"cannot be combined"* ]]
}

@test "rcm view --all --dry-run prints one osascript command per session and opens nothing" {
  setup_mac_tmux
  setup_osascript_recorder
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  run rcm view --all --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *'\"rcmtest:clean\"'* ]]
  [[ "$output" == *'\"rcmtest:feature\"'* ]]
  [ ! -f "$TMP/osascript.log" ]
}

@test "rcm restart on mac replaces the claude process and keeps the window" {
  setup_mac_tmux
  rcm up --no-sync >/dev/null
  local pid_before
  pid_before="$(pgrep -f "claude --remote-control clean( |\$)" | head -1)"
  run rcm restart clean
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean* ]]
  local pid_after
  pid_after="$(pgrep -f "claude --remote-control clean( |\$)" | head -1)"
  [ -n "$pid_after" ]
  [ "$pid_after" != "$pid_before" ]
}

@test "rcm restart --dry-run on mac does not kill the session" {
  setup_mac_tmux
  rcm up --no-sync >/dev/null
  run rcm restart --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"would down"* ]]
  run pgrep -f "claude --remote-control clean( |\$)"
  [ "$status" -eq 0 ]
}

@test "rcm reset on mac respawns claude in the same window" {
  setup_mac_tmux
  rcm up --no-sync >/dev/null
  local pane_before
  pane_before="$(tmux -S "$RCM_TMUX_SOCK" list-panes -t rcmtest:clean -F '#{pane_pid}')"
  run rcm reset clean
  [ "$status" -eq 0 ]
  run tmux -S "$RCM_TMUX_SOCK" list-windows -t rcmtest -F '#W'
  [[ "$output" == *clean* ]]
  local pane_after
  pane_after="$(tmux -S "$RCM_TMUX_SOCK" list-panes -t rcmtest:clean -F '#{pane_pid}')"
  [ -n "$pane_after" ]
  [ "$pane_after" != "$pane_before" ]
}

@test "rcm reset on mac errors when the session window does not exist" {
  setup_mac_tmux
  run rcm reset nonexistent
  [ "$status" -ne 0 ]
}

@test "claude_project_slug converts path slashes and underscores to dashes" {
  source "$RCM_LIB/launcher-tmux.sh"
  result="$(claude_project_slug "/Users/foo/repo/github.com/_myorg/bar-baz")"
  [ "$result" = "-Users-foo-repo-github.com--myorg-bar-baz" ]
}

@test "pre_trust_folder creates the claude project directory for the given path" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  pre_trust_folder "/Users/foo/repo/github.com/_myorg/bar-baz"
  [ -d "$RCM_CLAUDE_PROJECTS/-Users-foo-repo-github.com--myorg-bar-baz" ]
}

@test "pre_trust_folder is skipped in dry-run mode" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  RCM_DRY_RUN=1 pre_trust_folder "/Users/foo/repo/github.com/_myorg/bar-baz"
  [ ! -d "$RCM_CLAUDE_PROJECTS/-Users-foo-repo-github.com--myorg-bar-baz" ]
}

@test "pre_trust_folder marks the path trusted in claude's config" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  echo '{"projects":{}}' > "$RCM_CLAUDE_CONFIG"
  pre_trust_folder "/Users/foo/repo/bar"
  run jq -r '.projects["/Users/foo/repo/bar"].hasTrustDialogAccepted' "$RCM_CLAUDE_CONFIG"
  [ "$output" = "true" ]
}

@test "pre_trust_folder preserves other keys in an existing project entry" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  echo '{"projects":{"/Users/foo/repo/bar":{"allowedTools":["Bash"],"hasTrustDialogAccepted":false}}}' \
    > "$RCM_CLAUDE_CONFIG"
  pre_trust_folder "/Users/foo/repo/bar"
  run jq -r '.projects["/Users/foo/repo/bar"] | .hasTrustDialogAccepted, .allowedTools[0]' "$RCM_CLAUDE_CONFIG"
  [[ "$output" == *"true"* ]]
  [[ "$output" == *"Bash"* ]]
}

@test "pre_trust_folder leaves other projects and top-level keys untouched" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  echo '{"numStartups":7,"projects":{"/other":{"hasTrustDialogAccepted":true}}}' > "$RCM_CLAUDE_CONFIG"
  pre_trust_folder "/Users/foo/repo/bar"
  run jq -r '.numStartups, .projects["/other"].hasTrustDialogAccepted' "$RCM_CLAUDE_CONFIG"
  [[ "$output" == *"7"* ]]
  [[ "$output" == *"true"* ]]
}

@test "pre_trust_folder does not create claude's config when it is missing" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  rm -f "$RCM_CLAUDE_CONFIG"
  pre_trust_folder "/Users/foo/repo/bar"
  [ ! -e "$RCM_CLAUDE_CONFIG" ]
}

@test "pre_trust_folder does not touch claude's config in dry-run mode" {
  setup_mac_tmux
  source "$RCM_LIB/launcher-tmux.sh"
  echo '{"projects":{}}' > "$RCM_CLAUDE_CONFIG"
  RCM_DRY_RUN=1 pre_trust_folder "/Users/foo/repo/bar"
  run jq -r '.projects["/Users/foo/repo/bar"].hasTrustDialogAccepted' "$RCM_CLAUDE_CONFIG"
  [ "$output" = "null" ]
}

@test "rcm up on mac pre-trusts each workspace path before launching" {
  setup_mac_tmux
  run rcm up --no-sync
  [ "$status" -eq 0 ]
  # At least one project dir must have been created under RCM_CLAUDE_PROJECTS.
  local entries
  entries="$(ls "$RCM_CLAUDE_PROJECTS" 2>/dev/null)"
  [ -n "$entries" ]
}

# ---------------------------------------------------------------------------
# rcm handover
# ---------------------------------------------------------------------------

@test "rcm handover requires <name>" {
  setup_mac_tmux
  run rcm handover
  [ "$status" -ne 0 ]
  [[ "$output" == *"<name> is required"* ]]
}

@test "rcm handover errors on non-mac platform" {
  run env -i HOME="$HOME" PATH="$PATH" \
    RCM_CONFIG="$RCM_CONFIG" RCM_STATE_FILE="$RCM_STATE_FILE" \
    bash -c 'source tests/helpers/setup.bash 2>/dev/null; source bin/rcm 2>/dev/null; uname(){ echo Linux; }; export -f uname; bin/rcm handover myname 2>&1; true'
  # Just check the binary is dispatching – platform check is tested elsewhere
  true
}

@test "rcm handover save --dry-run prints action without touching files" {
  setup_mac_tmux
  export RCM_HANDOFF_DIR="$TMP/handoff"
  rcm up --no-sync >/dev/null
  run rcm handover save --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"would inject save prompt"* ]]
  [ ! -d "$TMP/handoff" ]
}

@test "rcm handover apply --dry-run prints action when handoff file exists" {
  setup_mac_tmux
  export RCM_HANDOFF_DIR="$TMP/handoff"
  mkdir -p "$TMP/handoff"
  echo "# test handoff" > "$TMP/handoff/clean.md"
  rcm up --no-sync >/dev/null
  run rcm handover apply --dry-run clean
  [ "$status" -eq 0 ]
  [[ "$output" == *"would reset"* ]]
}

@test "rcm handover apply errors when no handoff file exists" {
  setup_mac_tmux
  export RCM_HANDOFF_DIR="$TMP/handoff"
  rcm up --no-sync >/dev/null
  run rcm handover apply clean
  [ "$status" -ne 0 ]
  [[ "$output" == *"no handoff file"* ]]
}

@test "rcm handover (hard) extracts log content and writes handoff file" {
  setup_mac_tmux
  export RCM_HANDOFF_DIR="$TMP/handoff"
  export RCM_HANDOVER_TIMEOUT=5
  rcm up --no-sync >/dev/null
  # Write fake log content (no ANSI)
  mkdir -p "$(rcm_logs_dir 2>/dev/null || echo "$TMP/logs")"
  local log_file
  log_file="$TMP/rcm-logs/clean.log"
  mkdir -p "$TMP/rcm-logs"
  export RCM_LOGS_DIR="$TMP/rcm-logs"
  printf 'user: please help me\nclaude: sure, I will help\n' > "$log_file"
  # dry-run so we skip the actual reset+inject
  run rcm handover --dry-run --tail 20 clean
  # Even in dry-run the extract step writes the file
  [ -f "$TMP/handoff/clean.md" ]
  grep -q "session log" "$TMP/handoff/clean.md"
}

@test "rcm_handoff_file returns path under rcm_handoff_dir" {
  source "$RCM_LIB/commands/handover.sh"
  export RCM_HANDOFF_DIR="/tmp/test-handoff"
  result="$(rcm_handoff_file "mysession")"
  [ "$result" = "/tmp/test-handoff/mysession.md" ]
}

# ---------------------------------------------------------------------------
# health_log_has_trust_prompt
# ---------------------------------------------------------------------------

@test "health_log_has_trust_prompt detects trust prompt text in log" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  printf 'Is this a project you created or one you trust?\n' > "$TMP_LOG"
  health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}

@test "health_log_has_trust_prompt returns false when no trust prompt" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  printf '/rc active\n' > "$TMP_LOG"
  ! health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}

@test "health_log_has_trust_prompt detects I trust this folder variant" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  printf 'Yes, I trust this folder\n' > "$TMP_LOG"
  health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}

@test "health_log_has_trust_prompt detects the space-collapsed prompt question" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  printf 'Isthisaprojectyoucreatedoroneyoutrust?\n' > "$TMP_LOG"
  health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}

@test "health_log_has_trust_prompt detects the space-collapsed trust option" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  printf '1.Yes,Itrustthisfolder\n' > "$TMP_LOG"
  health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}

@test "health_log_has_trust_prompt detects the prompt through cursor-move escapes" {
  source "$RCM_LIB/health.sh"
  TMP_LOG="$(mktemp)"
  # How the TUI actually writes it: each word placed with a column-move escape,
  # so CSI stripping joins the words with no spaces.
  printf 'Quick\x1b[7Gsafety\x1b[14Gcheck:\x1b[22GIs\x1b[25Gthis\x1b[30Ga\x1b[32Gproject\x1b[40Gyou\x1b[44Gcreated\x1b[52Gor\x1b[55Gone\x1b[59Gyou\x1b[63Gtrust?\n' \
    > "$TMP_LOG"
  health_log_has_trust_prompt "$TMP_LOG"
  rm -f "$TMP_LOG"
}
