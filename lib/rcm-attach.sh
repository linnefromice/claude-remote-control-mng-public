#!/usr/bin/env bash
# lib/rcm-attach.sh
# Wrapper invoked by wt_view_windows (lib/launcher.sh) inside each Windows
# Terminal tab on the WSL tmux backend. It attaches the tab to one window of
# the shared `rcm` tmux session, so the tab is purely a viewer: closing it
# detaches the tmux client but leaves claude running in the window.
#
# It attaches through a per-tab GROUPED session (new-session -t <session>)
# rather than a bare `attach`, the same technique the mac viewer uses in
# lib/viewer-mac.sh — otherwise several tabs would fight over the session's
# one current-window pointer and all snap to the same window.
#
# Why a separate helper (not tmux inlined into the wt.exe command line):
#   wt.exe's `new-tab` parser treats `;` as a sub-command separator even
#   inside quotes, and mis-tokenizes nested `"`. The tmux grouped-attach
#   command needs both a literal `;` (tmux's own command separator) and
#   quoted window names. Passing just the session + window names as
#   positional args to this helper keeps the wt.exe command line flat, and
#   the tmux `;`/quoting lives here where a normal bash parses it.
#
# Usage:
#   rcm-attach.sh <tmux_session> <tmux_window>
set -eu

if [ "$#" -ne 2 ]; then
  echo "usage: rcm-attach.sh <tmux_session> <tmux_window>" >&2
  exit 2
fi

session="$1"
window="$2"

# Source tmux_grouped_attach_cmd relative to this script's own location so it
# works regardless of CWD and doesn't depend on RCM_ROOT being exported into
# the wt tab's shell.
HELPER_DIR="$(cd -P "$(dirname "$0")" && pwd)"
# shellcheck source=launcher-tmux.sh
source "$HELPER_DIR/launcher-tmux.sh"

# tmux_grouped_attach_cmd emits:
#   <tmux> new-session -t "<session>" \; select-window -t "<window>"
# The `\;` is a literal semicolon argument tmux reads as its command
# separator; eval lets this shell tokenize it (and the quotes) correctly,
# then exec replaces this process with the tmux client.
eval "exec $(tmux_grouped_attach_cmd "$session" "$window")"
