# Windows Terminal integration for `rcm view` on the WSL tmux backend.
#
# The mac analog is lib/viewer-mac.sh's ghostty_view_window. Here a "view" is a
# Windows Terminal tab attached to one window of the shared `rcm` tmux session,
# via lib/rcm-attach.sh — the same attach tab `rcm up` opens. Closing it only
# detaches; claude keeps running in tmux.
#
# Only meaningful on the tmux backend: under the wt backend each session already
# owns its Windows Terminal tab, so cmd_view refuses there (require_tmux_backend).

# Open (or, under RCM_DRY_RUN=1, print) a Windows Terminal tab attached to tmux
# window <name>. Delegates to wt_view_windows (lib/launcher.sh) with a
# single-window TSV so the tab is built exactly like the launch-time ones.
# <session> is accepted for signature parity with ghostty_view_window;
# wt_view_windows keys off rcm_tmux_session() for the session name.
# Usage: wsl_view_window <distro> <session> <name>
wsl_view_window() {
  local distro="$1" session="$2" name="$3"
  printf '%s\t\n' "$name" | wt_view_windows "$distro"
}
