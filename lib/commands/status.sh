# `rcm status` — show alive/dead state of tracked sessions.
# Depends on: lib/platform.sh, lib/state.sh, lib/config.sh
#             (validate_session_name), lib/commands/down.sh
#             (_rcm_down_pgrep), lib/transcript.sh (--activity).
cmd_status() {
  require_platform_any wsl mac || return 1

  local as_json=0 activity=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) as_json=1; shift ;;
      --activity) activity=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm status [--json] [--activity]
  Show alive/dead state of the sessions in the state file.
  --json       Emit a JSON array (one object per session) instead of plain text.
  --activity   Also show what each live claude is doing, read from its
               transcript: working / idle / asking (parked on a choice
               menu) / new, plus how long ago the transcript last changed.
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
  local _n _p _ts _g _extra
  while IFS=$'\t' read -r _n _p _ts _g _extra || [ -n "$_n" ]; do
    [ -z "$_n" ] && continue
    if [ -n "$_extra" ]; then
      echo "rcm status: malformed state row (>4 tab-separated fields): $_n" >&2
      return 1
    fi
    if [ -n "$_g" ]; then
      validate_session_name "$_g" "rcm status: state group" || return 1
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
    local n p ts g pids pid_list
    local jq_objs=()
    while IFS=$'\t' read -r n p ts g || [ -n "$n" ]; do
      [ -z "$n" ] && continue
      pids=$(_rcm_down_pgrep "$n" 2>/dev/null || true)
      if [ -n "$pids" ]; then
        pid_list="[$(printf '%s\n' $pids | paste -sd, -)]"
        local obj
        obj="$(jq -n \
          --arg name "$n" \
          --arg state "alive" \
          --argjson pids "$pid_list" \
          --arg ts "$ts" \
          --arg path "$p" \
          '{name:$name,state:$state,pids:$pids,launched_at:$ts,path:$path}')"
        if [ "$activity" -eq 1 ]; then
          obj="$(_rcm_status_activity_json "$n" "$obj")"
        fi
        jq_objs+=("$(jq -c --arg g "$g" '. + {group: (if $g == "" then null else $g end)}' <<< "$obj")")
      else
        jq_objs+=("$(jq -n \
          --arg name "$n" \
          --arg state "dead" \
          --arg ts "$ts" \
          --arg path "$p" \
          --arg g "$g" \
          '{name:$name,state:$state,pids:[],launched_at:$ts,path:$path,group:(if $g == "" then null else $g end)}')")
      fi
    done <<< "$rows"
    # Combine the per-row objects into one JSON array.
    printf '%s\n' "${jq_objs[@]}" | jq -s '.'
  else
    local n p ts g pids state gcol
    while IFS=$'\t' read -r n p ts g || [ -n "$n" ]; do
      [ -z "$n" ] && continue
      pids=$(_rcm_down_pgrep "$n" 2>/dev/null || true)
      gcol=""
      [ -n "$g" ] && gcol="   group=$g"
      if [ -n "$pids" ]; then
        state="alive"
        if [ "$activity" -eq 1 ]; then
          printf '[status] %-40s %s   %-8s %-9s pid=%s%s\n' "$n" "$state" \
            "$(session_activity "$n")" "$(_rcm_status_age "$n")" "$(printf '%s,' $pids | sed 's/,$//')" "$gcol"
        else
          printf '[status] %-40s %s   pid=%s%s\n' "$n" "$state" "$(printf '%s,' $pids | sed 's/,$//')" "$gcol"
        fi
      else
        state="dead"
        printf '[status] %-40s %s    (no process)%s\n' "$n" "$state" "$gcol"
      fi
    done <<< "$rows"
  fi
}

# "<N>s/m/h ago" since <name>'s transcript last changed, or "-".
_rcm_status_age() {
  local file age
  file="$(transcript_for_session "$1" 2>/dev/null)" || { echo "-"; return 0; }
  age="$(transcript_age_seconds "$file")" || { echo "-"; return 0; }
  if [ "$age" -lt 60 ]; then echo "${age}s ago"
  elif [ "$age" -lt 3600 ]; then echo "$((age / 60))m ago"
  else echo "$((age / 3600))h ago"; fi
}

# Add activity + transcript_age_seconds to a status JSON object.
_rcm_status_activity_json() {
  local name="$1" obj="$2" file age=null identity=""
  if file="$(transcript_for_session "$name" 2>/dev/null)"; then
    age="$(transcript_age_seconds "$file" 2>/dev/null || echo null)"
    identity="${file##*/}"; identity="${identity%.jsonl}"
  fi
  jq -c --arg a "$(session_activity "$name")" --argjson age "$age" --arg id "$identity" \
    '. + {activity:$a, transcript_age_seconds:$age, id:(if $id=="" then null else (.launched_at + ":" + $id) end)}' <<< "$obj"
}
