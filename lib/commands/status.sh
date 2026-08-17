# `rcm status` — show alive/dead state of tracked sessions.
# Depends on: lib/platform.sh, lib/state.sh, lib/config.sh
#             (validate_session_name), and lib/commands/down.sh
#             (_rcm_down_pgrep).
cmd_status() {
  require_platform_any wsl mac || return 1

  local as_json=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) as_json=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm status [--json]
  Show the running status of each session tracked in the rcm state file.
  --json   Emit a JSON array (one object per session) instead of plain text.
EOF
        return 0 ;;
      *)
        echo "rcm status: unknown argument: $1" >&2
        return 1 ;;
    esac
  done

  local rows
  rows="$(state_read)"
  if [ -z "$rows" ]; then
    if [ "$as_json" -eq 1 ]; then
      echo "[]"
    else
      echo "rcm status: no tracked sessions (state file empty)"
    fi
    return 0
  fi

  # Validate every row up-front (column count + name regex safety). Doing
  # this BEFORE any output means a malformed state file can't leave stdout
  # half-filled with broken JSON or partial text.
  local _n _p _ts _extra
  while IFS=$'\t' read -r _n _p _ts _extra || [ -n "$_n" ]; do
    [ -z "$_n" ] && continue
    if [ -n "$_extra" ]; then
      echo "rcm status: malformed state row (>3 tab-separated fields): $_n" >&2
      return 1
    fi
    if [ -z "$_p" ] || [ -z "$_ts" ]; then
      echo "rcm status: malformed state row (need name<TAB>path<TAB>launched_at): $_n" >&2
      return 1
    fi
    validate_session_name "$_n" "rcm status: state name" || return 1
  done <<< "$rows"

  if [ "$as_json" -eq 1 ]; then
    # Build the JSON array with jq so name/path/launched_at are properly
    # escaped (handles control chars, backslashes, etc. without us having
    # to enumerate every dangerous byte). pids becomes a JSON int array.
    local n p ts pids pid_list
    local jq_objs=()
    while IFS=$'\t' read -r n p ts || [ -n "$n" ]; do
      [ -z "$n" ] && continue
      pids=$(_rcm_down_pgrep "$n" 2>/dev/null || true)
      if [ -n "$pids" ]; then
        pid_list="[$(printf '%s\n' $pids | paste -sd, -)]"
        jq_objs+=("$(jq -n \
          --arg name "$n" \
          --arg state "alive" \
          --argjson pids "$pid_list" \
          --arg ts "$ts" \
          --arg path "$p" \
          '{name:$name,state:$state,pids:$pids,launched_at:$ts,path:$path}')")
      else
        jq_objs+=("$(jq -n \
          --arg name "$n" \
          --arg state "dead" \
          --arg ts "$ts" \
          --arg path "$p" \
          '{name:$name,state:$state,pids:[],launched_at:$ts,path:$path}')")
      fi
    done <<< "$rows"
    # Combine the per-row objects into one JSON array.
    printf '%s\n' "${jq_objs[@]}" | jq -s '.'
  else
    local n p ts pids state
    while IFS=$'\t' read -r n p ts || [ -n "$n" ]; do
      [ -z "$n" ] && continue
      pids=$(_rcm_down_pgrep "$n" 2>/dev/null || true)
      if [ -n "$pids" ]; then
        state="alive"
        printf '[status] %-40s %s   pid=%s\n' "$n" "$state" "$(printf '%s,' $pids | sed 's/,$//')"
      else
        state="dead"
        printf '[status] %-40s %s    (no process)\n' "$n" "$state"
      fi
    done <<< "$rows"
  fi
}
