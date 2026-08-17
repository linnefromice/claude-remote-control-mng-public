# `rcm reset` — relaunch claude inside an existing wt tab without
# closing it. Sends SIGUSR1 to the wrapper bash that runs claude under
# `script`; the wrapper's loop catches the signal, kills claude, and
# spawns a fresh one in the same pty / log file.
#
# Use this for "transient cloud error / cache overrun → reset claude
# but keep the tab" cases. For a full kill-and-reopen-new-tab cycle,
# use `rcm restart` instead.
#
# Depends on: lib/platform.sh, lib/config.sh (validate_session_name),
#             lib/wrappers.sh (rcm_wrapper_info_file).
cmd_reset() {
  require_platform_any wsl mac || return 1

  local name=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'EOF'
usage: rcm reset <name>
  Relaunch claude inside the existing wt tab (WSL) or tmux window
  (macOS) for session <name>, without closing it. Useful when claude
  itself is in a bad state (transient cloud error, cache overrun) but
  the tab + log capture are fine. For a full kill-and-reopen, use
  `rcm restart` instead.

  On WSL, <name> must match a session currently launched by rcm with
  the in-tab restart wrapper (i.e., launched after the rcm reset
  feature landed). Older sessions don't have the wrapper marker file;
  restart them once via `rcm restart <name>` to migrate.
EOF
        return 0 ;;
      -*)
        echo "rcm reset: unknown flag: $1" >&2
        return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          echo "rcm reset: unexpected extra argument: $1" >&2
          return 1
        fi
        shift ;;
    esac
  done

  if [ -z "$name" ]; then
    echo "rcm reset: <name> is required" >&2
    echo "usage: rcm reset <name>" >&2
    return 1
  fi

  validate_session_name "$name" "rcm reset: name" || return 1

  # macOS: claude runs directly in a tmux pane (no `script` wrapper / SIGUSR1
  # marker). `respawn-window -k` re-runs the window's original command —
  # relaunching claude in place, keeping the window and its pipe-pane log
  # (which survives respawn). This is the tmux analog of the WSL in-tab
  # restart.
  if [ "$(detect_platform)" = "mac" ]; then
    local session
    session="$(rcm_tmux_session)"
    if ! rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null | grep -qxF "$name"; then
      echo "rcm reset: no running tmux session '$name' in tmux session '$session'" >&2
      return 1
    fi
    if rcm_tmux respawn-window -k -t "$session:$name" 2>/dev/null; then
      printf '[reset] %-32s respawned in tmux window\n' "$name"
      return 0
    fi
    echo "rcm reset: failed to respawn tmux window '$name'" >&2
    return 1
  fi

  local info_file
  info_file="$(rcm_wrapper_info_file "$name")"
  if [ ! -f "$info_file" ]; then
    echo "rcm reset: no in-tab restart marker for '$name' at $info_file" >&2
    echo "rcm reset: the session may use an older launcher; run \`rcm restart $name\` once to migrate" >&2
    return 1
  fi

  local pid
  pid=$(awk -F= '/^pid=/ { print $2; exit }' "$info_file")
  if [ -z "$pid" ]; then
    echo "rcm reset: marker file $info_file has no pid= line" >&2
    return 1
  fi
  # Reject anything that isn't a positive integer — defense against a
  # hand-edited marker file.
  case "$pid" in
    ''|*[!0-9]*)
      echo "rcm reset: marker file $info_file has invalid pid '$pid'" >&2
      return 1 ;;
  esac
  # Liveness check intentionally calls `kill -0` directly rather than
  # going through ${RCM_KILL}; tests substitute the signal sender but
  # need the real process-exists probe to gate the dispatch test.
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "rcm reset: marker for '$name' points at stale pid $pid (process is gone); removing" >&2
    rm -f "$info_file"
    return 1
  fi

  # Defense against PID reuse: a SIGKILL'd wrapper leaves a stale
  # marker, and the kernel may later assign that PID to an unrelated
  # process. Verify the live process is still our wrapper by checking
  # its cmdline contains the helper script name. (Reads Linux /proc;
  # fine because this wrapper-marker branch only runs on WSL — macOS
  # reset returned earlier via tmux respawn-window.) Set
  # RCM_RESET_SKIP_CMDLINE_CHECK=1 to bypass for environments without
  # /proc.
  if [ "${RCM_RESET_SKIP_CMDLINE_CHECK:-}" != "1" ] && [ -r "/proc/$pid/cmdline" ]; then
    if ! grep -aq "rcm-launch-claude.sh" "/proc/$pid/cmdline"; then
      echo "rcm reset: marker for '$name' points at pid $pid but its cmdline doesn't look like our wrapper (likely PID reuse after a SIGKILL); removing" >&2
      rm -f "$info_file"
      return 1
    fi
  fi

  # `${RCM_KILL:-kill}` lets tests substitute a stub that records the
  # signal+pid without actually delivering it.
  if "${RCM_KILL:-kill}" -USR1 "$pid" 2>/dev/null; then
    printf '[reset] %-32s sent SIGUSR1 to wrapper pid=%s\n' "$name" "$pid"
  else
    echo "rcm reset: failed to signal pid $pid" >&2
    return 1
  fi
}
