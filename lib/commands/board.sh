# `rcm board` — a read-only "kitchen board": which sessions are waiting for an
# answer, which just finished, which are working. A loop writes
# `rcm status --json --activity` to status.json and python3's http.server
# serves it with share/board/index.html on 127.0.0.1 (expose it
# to other devices yourself, e.g. with `tailscale serve`). Nothing here can
# drive a session.
# Depends on: bin/rcm (status), python3 for `serve`.

board_dir() {
  printf '%s\n' "${RCM_BOARD_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/rcm/board}"
}

_board_is_uint() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -gt 0 ]; }

# Write status.json once: {generated_at, host, sessions:[...]}. The file is
# replaced atomically so the page never reads a half-written one. On failure
# the previous file is left in place and the error goes to stderr.
board_write_once() {
  local dir out tmp raw now host
  dir="$(board_dir)"
  mkdir -p "$dir" || return 1
  cp "$RCM_ROOT/share/board/index.html" "$RCM_ROOT/share/board/board.js" "$dir/" || return 1
  out="$dir/status.json"
  tmp="$(mktemp "$dir/.status.XXXXXX")" || return 1
  # RCM_BOARD_STATUS_CMD lets tests stub the status source.
  if [ -n "${RCM_BOARD_STATUS_CMD:-}" ]; then
    raw="$(bash -c "$RCM_BOARD_STATUS_CMD" 2>/dev/null)" || raw=""
  else
    raw="$("$RCM_ROOT/bin/rcm" status --json --activity 2>/dev/null)" || raw=""
  fi
  if ! jq -e 'type == "array"' >/dev/null 2>&1 <<< "$raw"; then
    rm -f "$tmp"
    echo "rcm board: rcm status did not return a JSON array; kept the previous status.json" >&2
    return 1
  fi
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  host="$(hostname -s 2>/dev/null || hostname)"
  jq -c --arg t "$now" --arg h "$host" \
    '{generated_at: $t, host: $h, sessions: map({name, state, activity, transcript_age_seconds: (.transcript_age_seconds // null)})}' \
    <<< "$raw" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$out"
}

cmd_board() {
  local sub="${1:-}"
  [ $# -gt 0 ] && shift
  case "$sub" in
    once) board_write_once && echo "rcm board: wrote $(board_dir)/status.json" ;;
    path) board_dir ;;
    serve) _board_serve "$@" ;;
    -h|--help|help|"")
      cat <<'EOF2'
usage: rcm board serve [--port N] [--interval S] | once | path
  A read-only board of sessions waiting for an answer / finished / working,
  meant for a tablet in another room. Nothing on it can drive a session.
  serve       Refresh status.json every S seconds (default 10) and serve the
              board on 127.0.0.1:N (default 8765) with python3's http.server.
              Runs in the foreground; Ctrl-C stops both. It binds to
              127.0.0.1 only; to reach it from a tablet, put something you
              trust in front of it, e.g. on a tailnet:
                tailscale serve --bg --https=N http://127.0.0.1:N
  once        Write status.json once (check / tests).
  path        Print the board directory (RCM_BOARD_DIR, default
              ${XDG_STATE_HOME:-~/.local/state}/rcm/board).
  Replies are never written to the board; it shows names and states only.
EOF2
      [ -z "$sub" ] && return 1 || return 0 ;;
    *) echo "rcm board: unknown subcommand: $sub (see rcm board --help)" >&2; return 1 ;;
  esac
}

_board_serve() {
  local port=8765 interval=10
  while [ $# -gt 0 ]; do
    case "$1" in
      --port) [ $# -ge 2 ] || { echo "rcm board: --port requires a value" >&2; return 1; }; port="$2"; shift 2 ;;
      --interval) [ $# -ge 2 ] || { echo "rcm board: --interval requires a value" >&2; return 1; }; interval="$2"; shift 2 ;;
      *) echo "rcm board serve: unknown option: $1" >&2; return 1 ;;
    esac
  done
  _board_is_uint "$port" && [ "$port" -le 65535 ] || { echo "rcm board: --port must be an integer 1-65535 (got: $port)" >&2; return 1; }
  _board_is_uint "$interval" || { echo "rcm board: --interval must be a positive integer (got: $interval)" >&2; return 1; }
  command -v python3 >/dev/null 2>&1 || { echo "rcm board: python3 is required for serve" >&2; return 1; }
  local dir; dir="$(board_dir)"
  board_write_once || true
  ( while :; do sleep "$interval"; board_write_once || true; done ) &
  local loop=$!
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$dir" >/dev/null 2>&1 &
  local srv=$!
  trap 'kill "$loop" "$srv" 2>/dev/null; wait "$loop" "$srv" 2>/dev/null; trap - INT TERM EXIT' INT TERM EXIT
  echo "rcm board: serving $dir on http://127.0.0.1:$port/ (refresh ${interval}s). Ctrl-C to stop."
  wait "$srv"
}
