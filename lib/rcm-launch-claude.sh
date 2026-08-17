#!/usr/bin/env bash
# lib/rcm-launch-claude.sh
# Wrapper invoked by lib/launcher.sh inside each Windows Terminal tab.
# Runs `claude` under a pty (via util-linux `script`) so its output is
# captured to a log file without claude switching into non-interactive
# `--print` mode (which it does when stdout is a non-TTY pipe).
#
# In-tab restart support:
#   The wrapper traps SIGUSR1. On receipt, it kills the current
#   `script` (which kills its child claude) and the surrounding loop
#   spawns a fresh `script` → fresh claude in the same tab, same pty,
#   same log file. `rcm reset <name>` triggers this by sending
#   SIGUSR1 to the wrapper PID recorded in the marker file at
#   `<wrappers_dir>/<name>.info`.
#
# `rcm down <name>`, by contrast, SIGTERMs `claude` directly (not the
# wrapper). claude exits → script exits → the wait below returns
# without `restart_requested` set → the wrapper loop breaks → bash
# exits → the wt tab closes per its closeOnExit profile.
#
# Why a separate helper at all:
#   wt.exe's `new-tab` argument parser is brittle around nested
#   double-quotes inside `bash -ilc "..."`. Doing
#       script --command "claude ..." LOG
#   directly inside the inner makes wt.exe mis-tokenize the inner.
#   Passing claude's argv as positional args to this helper sidesteps
#   that entirely — each positional comes in via the normal shell
#   parsing (single-quoted by the launcher), so no nested quoting is
#   needed in the wt.exe command line. The helper then uses
#   `printf %q` to rebuild a safely-quoted command string for script
#   to evaluate.
#
# Usage:
#   rcm-launch-claude.sh <workspace_path> <log_file> <session_name> <claude_argv>...
set -eu

if [ "$#" -lt 4 ]; then
  echo "usage: rcm-launch-claude.sh <workspace_path> <log_file> <session_name> <claude_argv>..." >&2
  exit 2
fi

path="$1"
log_file="$2"
session_name="$3"
shift 3

# Source the wrappers-dir helper relative to this script's own location
# so the helper works regardless of CWD and doesn't need RCM_ROOT.
HELPER_DIR="$(cd -P "$(dirname "$0")" && pwd)"
# shellcheck source=wrappers.sh
source "$HELPER_DIR/wrappers.sh"

cd -- "$path"

# Record this wrapper's PID so `rcm reset` can find it.
wrapper_dir="$(rcm_wrappers_dir)"
mkdir -p "$wrapper_dir"
wrapper_info="$(rcm_wrapper_info_file "$session_name")"
echo "pid=$$" > "$wrapper_info"

# Clean up the marker on normal exit (NOT on SIGUSR1 — we want the
# marker to persist across in-tab restarts because the wrapper PID
# stays the same). Verify the marker still points at OUR PID before
# removing it; a fresher wrapper for the same session name may have
# overwritten the marker, and we mustn't delete its claim.
cleanup() {
  if [ -f "$wrapper_info" ] && grep -q "^pid=$$\$" "$wrapper_info" 2>/dev/null; then
    rm -f "$wrapper_info"
  fi
}
trap cleanup EXIT

# printf '%q ' produces shell-safe quoting for each argv element so the
# string `sh -c` runs (inside script) reconstructs the original argv
# even if a value contains shell metacharacters.
cmd_string=$(printf '%q ' "$@")

# In-tab restart trigger. SIGUSR1 → set flag, kill the running script
# (which kills its child claude), and let the surrounding loop spawn a
# fresh claude.
restart_requested=0
on_usr1() {
  restart_requested=1
  if [ -n "${SCRIPT_PID:-}" ]; then
    kill "$SCRIPT_PID" 2>/dev/null || true
  fi
}
trap on_usr1 USR1

while :; do
  restart_requested=0
  iter_start=$SECONDS

  # Run script in the background so the SIGUSR1 trap can fire while we
  # wait. `wait` returns non-zero when interrupted by a signal; tolerate.
  script -q --append --return --flush --command "$cmd_string" "$log_file" &
  SCRIPT_PID=$!
  wait "$SCRIPT_PID" 2>/dev/null || true

  if [ "$restart_requested" -eq 1 ]; then
    # Backoff if the iteration died very quickly (e.g. `script` missing,
    # or claude can't even start). Without it, an immediate-fail combined
    # with a still-pending SIGUSR1 would tight-loop and flood the log.
    if [ $((SECONDS - iter_start)) -lt 2 ]; then
      printf '[rcm] script exited within 2s; backing off 1s before relaunch\n' >&2
      sleep 1
    fi
    printf '\n[rcm] reset requested — relaunching claude in this tab...\n' >&2
    continue
  fi
  break
done
