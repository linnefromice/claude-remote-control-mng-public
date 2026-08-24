# Output formatters for rcm.
# Requires bash 4+.

# Format a single sync result line.
# Usage: log_sync <name> <status> <message>
# Status: "ok" | "warn:*" | "skip"
log_sync() {
  local name="$1" status="$2" message="$3"
  local symbol padded_name
  case "$status" in
    ok) symbol="✓" ;;
    warn:*) symbol="!" ;;
    skip) symbol="×" ;;
    *) symbol="?" ;;
  esac
  # Pad name to 8 columns for tidy alignment (truncation acceptable)
  padded_name=$(printf '%-8s' "$name")
  printf '[sync] %s%s %s\n' "$padded_name" "$symbol" "$message"
}

log_launch() {
  local count="$1"
  printf '[launch] opening %d session(s)...\n' "$count"
}

# Format a single post-launch verification result line.
# Usage:
#   log_health <name> active
#   log_health <name> <last_state> <timeout_secs> <resets>
#
# <last_state> is health_log_state's verdict. `failed` gets its own wording
# because it calls for a different action: the session DID reach the server
# and then lost it, and a dropped connection caused by `OAuth token
# unavailable` needs `/login` in the session rather than another reset. The
# reason is on the log line just before the marker, so point the reader there.
# Any other non-active state means no marker appeared at all.
log_health() {
  local name="$1" state="$2"
  if [ "$state" = "active" ]; then
    printf '[verify] %-40s active\n' "$name"
    return 0
  fi
  local timeout="${3:-?}" resets="${4:-0}"
  if [ "$state" = "failed" ]; then
    printf '[verify] %-40s FAILED (remote control disconnected after %ss, %s resets; see `rcm logs %s` — an OAuth failure needs /login, not a reset)\n' \
      "$name" "$timeout" "$resets" "$name"
  else
    printf '[verify] %-40s FAILED (no Remote Control active after %ss, %s resets)\n' \
      "$name" "$timeout" "$resets"
  fi
}
