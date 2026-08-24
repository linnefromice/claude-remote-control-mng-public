# Remote-control health probing for launched sessions.
# Requires bash 4+ and (for log-path resolution) lib/logs.sh sourced first.
#
# WHAT THIS CAN AND CANNOT SEE
#   These helpers inspect each session's captured log for the remote-control
#   status marker that `claude --remote-control` prints once its local
#   handshake starts — current claude renders it as `/rc active` (older
#   builds printed `Remote Control active`); both wordings are matched. That
#   proves claude STARTED and got far enough to attempt a remote-control
#   connection — it does NOT prove the session is reachable from the cloud.
#
#   Observed failure mode (PC crash → relaunch): the local log showed
#   `Remote Control active` while the cloud side was stale and the tab was
#   unusable. A log-based probe necessarily classifies that as `active`
#   (healthy). So `rcm up --verify` catches "claude never started" and
#   "stuck on `connecting…`", but a locally-active-yet-cloud-stale session
#   is a blind spot — recover those with a manual `rcm reset <name>`.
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
# Usage: health_log_state <log_file> [start_byte]  ->  "active"|"connecting"|"unknown"
#   - missing file / no new content -> unknown
#   - new content has any active marker (see ACTIVE WORDINGS) -> active
#   - else new content has a connecting marker -> connecting
#   - otherwise -> unknown
# A successful start prints `connecting…` then the active message, and the
# active message persists, so presence checks are order-independent. `active`
# is therefore tested FIRST — a log almost always contains both.
#
# ACTIVE WORDINGS
#   claude has used three renderings, all of which must match:
#     `Remote Control active`      — historical
#     `/rc active`                 — intermediate
#     `/remote-control is active`  — claude 2.1.x (by far the most common in
#                                    real logs, and the one a `/rc`-keyed
#                                    matcher silently missed, which made
#                                    `up --verify` reset healthy sessions)
#   Do NOT loosen these into a bare `/rc` prefix test: real logs contain
#   `/rcm-article`, `/rcm-launch-claude` and similar slash commands that share
#   it.
health_log_state() {
  local log_file="$1" start_byte="${2:-0}"
  [ -f "$log_file" ] || { echo "unknown"; return 0; }
  # `tail -c +N` is 1-indexed and emits from byte N onward, so +1 means the
  # whole file (start_byte 0) and +<size+1> means "only bytes appended
  # since". Strip ANSI escapes (same approach as reading `rcm logs`) before
  # matching, since the TUI interleaves cursor codes within the marker text.
  local stripped
  stripped="$(tail -c +"$((start_byte + 1))" "$log_file" 2>/dev/null \
    | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g')"
  # Match both the historical wording (`Remote Control active`) and the
  # current claude rendering (`/rc active`). For `connecting`, claude
  # interleaves a cursor-move escape between `/rc` and `connecting`, so after
  # CSI stripping they join as `/rcconnecting` — allow optional whitespace.
  if printf '%s' "$stripped" \
       | grep -qE '((Remote Control|/rc)[[:space:]]*active|/remote-control[[:space:]]*is[[:space:]]*active)'; then
    echo "active"
  elif printf '%s' "$stripped" | grep -qE '(Remote Control|/rc)[[:space:]]*connecting'; then
    echo "connecting"
  else
    echo "unknown"
  fi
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
    | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g')"
  # The TUI positions each word with a cursor-move escape, so after CSI
  # stripping the words join with no spaces at all
  # (`Isthisaprojectyoucreatedoroneyoutrust?`). Allow optional whitespace
  # between every word — same trap `health_log_state` handles for
  # `/rc connecting`.
  printf '%s' "$stripped" \
    | grep -qE '(I[[:space:]]*trust[[:space:]]*this[[:space:]]*folder|Is[[:space:]]*this[[:space:]]*a[[:space:]]*project[[:space:]]*you[[:space:]]*(created|trust))'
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
