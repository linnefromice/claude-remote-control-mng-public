# Remote-control health probing for launched sessions.
# Requires bash 4+ and (for log-path resolution) lib/logs.sh sourced first.
#
# WHAT THIS CAN AND CANNOT SEE
#   These helpers read each session's captured log and report what CLAUDE
#   ITSELF last said about its remote-control connection. That is a report of
#   claude's belief, not an independent reachability check: nothing here talks
#   to the cloud.
#
#   What it does catch: claude never started, claude stuck on `connecting…`,
#   and — since `failed` was added — a connection claude noticed it had lost
#   (`/rc failed`, `Remote Control disconnected`). The last of those was
#   previously invisible: classification was by PRESENCE of a marker, so a
#   session that connected once kept its `active` message forever and read as
#   healthy for the rest of the log's life. State is now taken from the LAST
#   marker instead (see health_log_state).
#
#   What it still cannot catch: a session the cloud has given up on while
#   claude's own footer still says active. Observed once after a PC crash →
#   relaunch: locally active, remotely unusable. No log-based probe can see
#   that; recover with a manual `rcm reset <name>`.
#
# WHY OFFSETS MATTER
#   The launcher captures each session under `script --append`, so a log
#   file ACCUMULATES across runs. After a crash-and-relaunch, the file
#   still ends with the previous run's `Remote Control active`. Callers
#   that want to verify the CURRENT run must record the log's byte size
#   immediately before launch and pass it as <start_byte>, so only output
#   appended by the new run is examined.

# Classify a log file's remote-control state, optionally ignoring the
# first <start_byte> bytes (output from prior runs).
# Usage: health_log_state <log_file> [start_byte]
#   -> "active" | "connecting" | "failed" | "unknown"
#
# CLASSIFIED BY THE LAST MARKER, NOT BY PRESENCE
#   The status markers below are the TUI FOOTER, re-rendered on every screen
#   update, so the one nearest the end of the log is the current state. Only
#   `/remote-control is active` is a one-shot message. That asymmetry is why a
#   presence test is wrong: a session that connected and later dropped keeps
#   its active message forever and would read as healthy for the rest of the
#   log's life. Take the last marker and map it.
#
# MARKERS  (all allow `[[:space:]]*` between words: the TUI positions each word
#           with a cursor-move escape, so CSI stripping can join them with no
#           space at all — `/remote-controlisactive`)
#   active      `/remote-control is active`  claude 2.1.x, the common one
#               `/rc active`                 intermediate
#               `Remote Control active`      historical
#   connecting  `/rc connecting`             first connect
#               `/rc reconnecting`           retrying — same actionable state
#   failed      `/rc failed`
#               `Remote Control failed`
#               `Remote Control disconnected`
#
#   Do NOT loosen these into a bare `/rc` prefix test: real logs contain
#   `/rcm-article`, `/rcm-launch-claude` and similar slash commands that share
#   it.
#
# WHAT `failed` DOES AND DOESN'T TELL YOU
#   It means the local end reports remote control down. `rcm reset` often
#   fixes it (a respawned claude opens a fresh remote-control session), but
#   not when the cause is `OAuth token unavailable` — that needs `/login` in
#   the session. The log line right before the marker says which.
health_log_state() {
  local log_file="$1" start_byte="${2:-0}"
  [ -f "$log_file" ] || { echo "unknown"; return 0; }
  # `tail -c +N` is 1-indexed and emits from byte N onward, so +1 means the
  # whole file (start_byte 0) and +<size+1> means "only bytes appended
  # since". Strip ANSI escapes (same approach as reading `rcm logs`) before
  # matching, since the TUI interleaves cursor codes within the marker text.
  # LC_ALL=C: start_byte can land inside a multibyte character, and BSD sed
  # under a UTF-8 locale aborts on the broken sequence ("illegal byte
  # sequence"), leaving nothing to match. Every marker is ASCII.
  local stripped
  stripped="$(tail -c +"$((start_byte + 1))" "$log_file" 2>/dev/null \
    | LC_ALL=C sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g')"

  # Every marker ends with the keyword that names its state, so the `case`
  # below can key on the tail of whichever one came last.
  local re='(/remote-control[[:space:]]*is[[:space:]]*active'
  re+='|(Remote[[:space:]]*Control|/rc)[[:space:]]*active'
  re+='|(Remote[[:space:]]*Control|/rc)[[:space:]]*(re)?connecting'
  re+='|(Remote[[:space:]]*Control|/rc)[[:space:]]*failed'
  re+='|Remote[[:space:]]*Control[[:space:]]*disconnected)'

  local last
  last="$(printf '%s' "$stripped" | LC_ALL=C grep -aoE "$re" | tail -1)"

  case "$last" in
    *active)                echo "active" ;;
    *connecting)            echo "connecting" ;;
    *failed|*disconnected)  echo "failed" ;;
    *)                      echo "unknown" ;;
  esac
}

# Detect Claude's interactive folder-trust prompt in a log, examining only
# bytes appended after <start_byte>. Returns 0 (true) when the prompt is
# present, 1 otherwise. Used by the --verify loop to auto-answer the prompt
# via `tmux send-keys` so it doesn't block Remote Control from starting.
# Usage: health_log_has_trust_prompt <log_file> [start_byte]
health_log_has_trust_prompt() {
  local log_file="$1" start_byte="${2:-0}"
  [ -f "$log_file" ] || return 1
  local stripped
  stripped="$(tail -c +"$((start_byte + 1))" "$log_file" 2>/dev/null \
    | LC_ALL=C sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g')"
  # The TUI positions each word with a cursor-move escape, so after CSI
  # stripping the words join with no spaces at all
  # (`Isthisaprojectyoucreatedoroneyoutrust?`). Allow optional whitespace
  # between every word — same trap `health_log_state` handles for
  # `/rc connecting`.
  printf '%s' "$stripped" \
    | LC_ALL=C grep -aqE '(I[[:space:]]*trust[[:space:]]*this[[:space:]]*folder|Is[[:space:]]*this[[:space:]]*a[[:space:]]*project[[:space:]]*you[[:space:]]*(created|trust))'
}

# Current size of a session's log in bytes (0 if absent). Callers record
# this before launch to use as the <start_byte> baseline afterward.
# Usage: health_log_size <log_file>
health_log_size() {
  local log_file="$1"
  [ -f "$log_file" ] || { echo 0; return 0; }
  # `wc -c < file` is portable (GNU + BSD); may pad with spaces, which
  # bash arithmetic tolerates downstream.
  wc -c < "$log_file" 2>/dev/null || echo 0
}

# Wait until a single session's log reaches the `active` state, examining
# only bytes appended after <start_byte>.
# Usage: health_wait_active <session_name> <timeout_secs> <poll_secs> [start_byte]
# Returns 0 as soon as the log is `active`; 1 if <timeout_secs> elapse
# first. Resolves the log path via rcm_log_file (lib/logs.sh).
health_wait_active() {
  local name="$1" timeout="$2" poll="$3" start_byte="${4:-0}"
  local log_file
  log_file="$(rcm_log_file "$name")"
  local start=$SECONDS
  while :; do
    if [ "$(health_log_state "$log_file" "$start_byte")" = "active" ]; then
      return 0
    fi
    [ $((SECONDS - start)) -ge "$timeout" ] && return 1
    sleep "$poll"
  done
}
