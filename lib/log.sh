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
#   log_health <name> failed <timeout_secs> <resets>
log_health() {
  local name="$1" state="$2"
  if [ "$state" = "active" ]; then
    printf '[verify] %-40s active\n' "$name"
  else
    local timeout="${3:-?}" resets="${4:-0}"
    printf '[verify] %-40s FAILED (no Remote Control active after %ss, %s resets)\n' \
      "$name" "$timeout" "$resets"
  fi
}
