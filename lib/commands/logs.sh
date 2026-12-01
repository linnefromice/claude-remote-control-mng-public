# `rcm logs` — show or tail the stdout/stderr captured from a tracked
# session. The launcher captures claude's output to `<name>.log` in append
# mode (`script` on WSL, `tmux pipe-pane` on the tmux backend), so the file
# grows across every (re)launch of the session.
# Depends on: lib/config.sh (validate_session_name), lib/logs.sh
#             (rcm_log_file).
cmd_logs() {
  local name="" follow=0 show_path=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -f|--follow) follow=1; shift ;;
      --path) show_path=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm logs [-f|--follow] [--path] <name>
  Print the captured stdout/stderr of session <name>.
  -f, --follow   Live-tail the log instead of paging through it.
  --path         Just print the absolute log file path and exit.
  <name>         The canonical (post-suffix) session name — match the
                 names shown by `rcm status` / `rcm list`.
EOF
        return 0 ;;
      -*)
        echo "rcm logs: unknown flag: $1" >&2
        return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          echo "rcm logs: unexpected extra argument: $1" >&2
          return 1
        fi
        shift ;;
    esac
  done

  if [ -z "$name" ]; then
    echo "rcm logs: <name> is required" >&2
    echo "usage: rcm logs [-f|--follow] [--path] <name>" >&2
    return 1
  fi
  validate_session_name "$name" "rcm logs: name" || return 1

  local log_file
  log_file="$(rcm_log_file "$name")"

  if [ "$show_path" -eq 1 ]; then
    echo "$log_file"
    return 0
  fi

  if [ ! -f "$log_file" ]; then
    echo "rcm logs: log file not found: $log_file" >&2
    echo "rcm logs: (the session may have never been launched, or its log dir was deleted)" >&2
    return 1
  fi

  if [ "$follow" -eq 1 ]; then
    exec tail -F "$log_file"
  else
    # Use less when a pager is appropriate, else cat (e.g. piped to another
    # command, or non-tty). less wraps long lines and is the standard
    # interactive viewer.
    if [ -t 1 ] && command -v less >/dev/null 2>&1; then
      exec less "$log_file"
    else
      exec cat "$log_file"
    fi
  fi
}
