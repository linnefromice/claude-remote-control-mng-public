# `rcm view` — open a running mac session as a new Ghostty tab, attached
# directly to its tmux window. Complements `rcm reset`: reset relaunches
# claude inside a window, view just gets a human into that window fast
# (WSL doesn't need this — each session already has its own Windows
# Terminal tab).
#
# Depends on: lib/platform.sh (require_platform_any), lib/config.sh
#             (validate_session_name), lib/launcher-tmux.sh (rcm_tmux,
#             rcm_tmux_session), lib/viewer-mac.sh (ghostty_view_window).
cmd_view() {
  require_platform_any mac || return 1

  local name=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'EOF'
usage: rcm view [--dry-run] <name>
  Open a new Ghostty tab (or window, if none exist) attached directly to
  the tmux window for session <name>, inside the shared rcm tmux session.
  <name> must match a session currently visible in `rcm status` / `tmux
  list-windows -t rcm` — the canonical post-suffix name, same convention
  as `rcm down --name` and `rcm reset <name>`.

  --dry-run   Print the osascript command without opening Ghostty
              (equivalent to RCM_DRY_RUN=1).
EOF
        return 0 ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      -*)
        echo "rcm view: unknown flag: $1" >&2
        return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          echo "rcm view: unexpected extra argument: $1" >&2
          return 1
        fi
        shift ;;
    esac
  done

  if [ -z "$name" ]; then
    echo "rcm view: <name> is required" >&2
    echo "usage: rcm view [--dry-run] <name>" >&2
    return 1
  fi

  validate_session_name "$name" "rcm view: name" || return 1

  local session
  session="$(rcm_tmux_session)"
  if ! rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null | grep -qxF "$name"; then
    echo "rcm view: no running tmux window '$name' in tmux session '$session' (check \`rcm status\`)" >&2
    return 1
  fi

  ghostty_view_window "$session" "$name"
}
