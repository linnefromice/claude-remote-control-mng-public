# `rcm handover` — capture session context and inject it into a fresh session.
#
# Three forms:
#   rcm handover save <name>   — ask the running Claude to write a handoff note
#                                to a file; wait for the file and print it.
#                                Use while Claude is still interactive but stuck.
#   rcm handover apply <name>  — reset the session and prime the new Claude
#                                with the saved handoff note file.
#   rcm handover <name>        — hard-hang fallback: extract context from the
#                                session log, then apply automatically.
#
# Typical workflows:
#   Soft hang (Claude still talks):
#     rcm handover save <name>   # Claude writes handoff → you review it
#     rcm handover apply <name>  # reset + inject
#
#   Hard hang (Claude unresponsive):
#     rcm handover <name>        # extract from log + reset + inject
#
# Depends on: lib/platform.sh (require_platform_any),
#             lib/config.sh (validate_session_name),
#             lib/launcher-tmux.sh (rcm_tmux, rcm_tmux_session),
#             lib/health.sh (health_wait_active, health_log_size),
#             lib/logs.sh (rcm_log_file),
#             lib/commands/reset.sh (cmd_reset).

# Resolve the directory that stores handoff note files.
# Override via RCM_HANDOFF_DIR (handy for tests).
rcm_handoff_dir() {
  if [ -n "${RCM_HANDOFF_DIR:-}" ]; then
    echo "$RCM_HANDOFF_DIR"
    return 0
  fi
  local base="${XDG_STATE_HOME:-$HOME/.local/state}"
  echo "$base/rcm/handoff"
}

# Return the handoff file path for a session name.
rcm_handoff_file() {
  local name="$1"
  echo "$(rcm_handoff_dir)/${name}.md"
}

# Strip ANSI/VT escape codes and carriage returns from stdin.
# Matches the same pattern used in lib/health.sh so both stay consistent.
_handover_strip_ansi() {
  sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' \
    | sed 's/\x1b[()][AB012]//g' \
    | sed 's/\r//g'
}

# Extract readable lines from the tail of a session log for hard-hang mode.
# Usage: _handover_extract_log <log_file> <tail_lines>
_handover_extract_log() {
  local log_file="$1" tail_lines="$2"
  tail -n "$tail_lines" "$log_file" \
    | _handover_strip_ansi \
    | grep -E '.{5,}' \
    | grep -v '^[[:space:]]*$'
}

# --- save -------------------------------------------------------------------

_handover_save() {
  local name="$1"
  local timeout="${RCM_HANDOVER_TIMEOUT:-60}"
  local poll="${RCM_HANDOVER_POLL:-2}"
  local session handoff_file

  session="$(rcm_tmux_session)"

  if ! rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null | grep -qxF "$name"; then
    echo "rcm handover: no running tmux window '$name' in session '$session' (check \`rcm status\`)" >&2
    return 1
  fi

  handoff_file="$(rcm_handoff_file "$name")"

  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    echo "[handover] would inject save prompt for '$name' → $handoff_file"
    return 0
  fi

  mkdir -p "$(rcm_handoff_dir)"

  local msg="Please write a handoff note to ${handoff_file} covering: current task, what was in progress, key context, decisions made, and next steps. Be concise but complete. Write the note to that exact file path now."

  echo "[handover] injecting save prompt into '$name'..."
  rcm_tmux send-keys -t "$(rcm_tmux_window "$name" "$session")" "$msg" Enter

  printf '[handover] waiting up to %ss for handoff file' "$timeout"
  local start=$SECONDS
  while [ $((SECONDS - start)) -lt "$timeout" ]; do
    if [ -f "$handoff_file" ]; then
      echo ""
      echo "[handover] handoff note ready: $handoff_file"
      echo ""
      cat "$handoff_file"
      return 0
    fi
    printf '.'
    sleep "$poll"
  done
  echo ""

  echo "rcm handover: timed out waiting for $handoff_file" >&2
  echo "rcm handover: Claude may not have responded; try \`rcm handover $name\` for hard-hang extraction" >&2
  return 1
}

# --- apply ------------------------------------------------------------------

_handover_apply() {
  local name="$1"
  local handoff_file
  handoff_file="$(rcm_handoff_file "$name")"

  if [ ! -f "$handoff_file" ]; then
    echo "rcm handover: no handoff file found at $handoff_file" >&2
    echo "rcm handover: run \`rcm handover save $name\` first, or \`rcm handover $name\` for hard-hang mode" >&2
    return 1
  fi

  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    echo "[handover] would reset '$name' and inject: read $handoff_file"
    return 0
  fi

  local log_file baseline session
  log_file="$(rcm_log_file "$name")"
  baseline="$(health_log_size "$log_file")"
  session="$(rcm_tmux_session)"

  echo "[handover] resetting '$name'..."
  cmd_reset "$name" || return 1

  local timeout="${RCM_HANDOVER_TIMEOUT:-60}"
  echo "[handover] waiting for Remote Control to become active (up to ${timeout}s)..."
  if ! health_wait_active "$name" "$timeout" 1 "$baseline"; then
    echo "rcm handover: timed out waiting for '$name' to become active after reset" >&2
    return 1
  fi

  # Brief delay after RC active so the TUI input field is ready to accept input.
  local inject_delay="${RCM_HANDOVER_INJECT_DELAY:-1}"
  [ "$inject_delay" -gt 0 ] && sleep "$inject_delay"

  local msg="I'm resuming from the previous session. Please read ${handoff_file} for context and continue from there."
  echo "[handover] injecting handoff prompt into '$name'..."
  rcm_tmux send-keys -t "$(rcm_tmux_window "$name" "$session")" "$msg" Enter

  rm -f "$handoff_file"
  echo "[handover] '$name' handed over successfully"
}

# --- hard (log extraction) --------------------------------------------------

_handover_hard() {
  local name="$1" tail_lines="$2"
  local log_file handoff_file

  log_file="$(rcm_log_file "$name")"
  handoff_file="$(rcm_handoff_file "$name")"

  if [ ! -f "$log_file" ]; then
    echo "rcm handover: no log file found for '$name' at $log_file" >&2
    return 1
  fi

  mkdir -p "$(rcm_handoff_dir)"

  echo "[handover] extracting context from log (last $tail_lines lines)..."
  {
    printf '# Handoff note (auto-extracted from session log)\n'
    printf '# Session: %s\n\n' "$name"
    printf '## Recent session output (ANSI-stripped)\n\n'
    _handover_extract_log "$log_file" "$tail_lines"
  } > "$handoff_file"

  echo "[handover] context written to $handoff_file"
  _handover_apply "$name"
}

# --- main dispatcher --------------------------------------------------------

cmd_handover() {

  local sub="" name="" tail_lines=150

  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'EOF'
usage: rcm handover save <name>    Ask Claude to write a handoff note, then wait
                                   for the file and display its contents.
       rcm handover apply <name>   Reset the session and prime the new Claude
                                   with the saved handoff note.
       rcm handover <name>         Hard-hang mode: extract context from log,
                                   reset, and inject automatically.

Options:
  --tail N      Lines of log to use in hard-hang extraction (default 150).
  --timeout S   Seconds to wait for handoff file / RC active (default 60).
  --dry-run     Print actions without executing them.
EOF
        return 0 ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      --tail)
        [ $# -lt 2 ] && { echo "rcm handover: --tail requires a value" >&2; return 1; }
        tail_lines="$2"; shift 2 ;;
      --timeout)
        [ $# -lt 2 ] && { echo "rcm handover: --timeout requires a value" >&2; return 1; }
        export RCM_HANDOVER_TIMEOUT="$2"; shift 2 ;;
      save|apply)
        [ -n "$sub" ] && { echo "rcm handover: unexpected extra argument: $1" >&2; return 1; }
        sub="$1"; shift ;;
      -*)
        echo "rcm handover: unknown flag: $1" >&2; return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          echo "rcm handover: unexpected extra argument: $1" >&2; return 1
        fi
        shift ;;
    esac
  done

  if [ -z "$name" ]; then
    echo "rcm handover: <name> is required" >&2
    echo "usage: rcm handover [save|apply] <name>" >&2
    return 1
  fi

  validate_session_name "$name" "rcm handover: name" || return 1

  require_tmux_backend || return 1

  case "${sub:-hard}" in
    save)  _handover_save  "$name" ;;
    apply) _handover_apply "$name" ;;
    hard)  _handover_hard  "$name" "$tail_lines" ;;
  esac
}
