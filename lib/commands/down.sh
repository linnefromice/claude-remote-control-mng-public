# `rcm down` — terminate claude --remote-control sessions tracked by rcm.
# Depends on: lib/platform.sh, lib/state.sh, lib/config.sh
#             (validate_session_name).
_cmd_down_one() {
  require_platform_any wsl mac || return 1

  local target_name="" target_group="" force=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --name)
        if [ $# -lt 2 ]; then
          echo "rcm down: --name requires a value" >&2
          return 1
        fi
        target_name="$2"
        shift 2
        ;;
      --group)
        if [ $# -lt 2 ]; then
          echo "rcm down: --group requires a value" >&2
          return 1
        fi
        target_group="$2"
        shift 2
        ;;
      --force) force=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm down [--name <name>... | --group <group>] [--force]
  Terminate claude --remote-control sessions launched by rcm.
  --name N   Only terminate the session named N (repeatable).
  --group G  Only terminate the sessions launched with --group G.
  --force    Send SIGKILL immediately instead of SIGTERM with grace.
EOF
        return 0
        ;;
      *)
        echo "rcm down: unknown argument: $1" >&2
        return 1
        ;;
    esac
  done

  if [ -n "$target_name" ] && [ -n "$target_group" ]; then
    echo "rcm down: pass --name or --group, not both" >&2
    return 1
  fi

  local names=()
  if [ -n "$target_group" ]; then
    validate_session_name "$target_group" "rcm down: --group" || return 1
    while IFS= read -r n; do
      [ -n "$n" ] && names+=("$n")
    done < <(state_names_in_group "$target_group")
    if [ "${#names[@]}" -eq 0 ]; then
      echo "rcm down: no tracked sessions in group '$target_group'"
      return 0
    fi
    local m
    for m in "${names[@]}"; do
      validate_session_name "$m" "rcm down: state file name" || return 1
    done
  elif [ -n "$target_name" ]; then
    # Even targeted down names go through the same validator so a hand-edited
    # state file or a typo can't slip a regex metachar into pgrep.
    validate_session_name "$target_name" "rcm down: --name" || return 1
    names=("$target_name")
  else
    while IFS= read -r n; do
      [ -n "$n" ] && names+=("$n")
    done < <(state_names)
    # Defense-in-depth: a hand-edited state file could contain a name with
    # regex metacharacters. Validate every name read from disk before it
    # reaches pgrep -f, the same way --name input is validated.
    local m
    for m in "${names[@]}"; do
      validate_session_name "$m" "rcm down: state file name" || return 1
    done
  fi

  if [ "${#names[@]}" -eq 0 ]; then
    echo "rcm down: no tracked sessions (state file empty)"
    return 0
  fi

  local sig="TERM"
  [ "$force" -eq 1 ] && sig="KILL"

  # Track which names had live PIDs on pass 1, so the escalation pass only
  # SIGKILLs targets we already SIGTERMed (not unrelated processes that
  # happened to spawn during the grace period).
  local killed_names=() n pids
  for n in "${names[@]}"; do
    pids=$(_rcm_down_pgrep "$n" || true)
    if [ -z "$pids" ]; then
      printf '[down] %-12s %s\n' "$n" "(no process)"
      continue
    fi
    # shellcheck disable=SC2086
    kill -"$sig" $pids 2>/dev/null || true
    killed_names+=("$n")
    printf '[down] %-12s sent SIG%s to: %s\n' "$n" "$sig" "$(printf '%s ' $pids)"
  done

  # Grace period + escalation for SIGTERM. Poll instead of sleeping a flat
  # 2s, so we return as soon as the SIGTERMs have taken effect and stay
  # responsive to Ctrl+C between polls.
  if [ "$sig" = "TERM" ] && [ "${#killed_names[@]}" -gt 0 ]; then
    local i=0
    while [ $i -lt 20 ]; do
      local still_alive=0
      for n in "${killed_names[@]}"; do
        if _rcm_down_pgrep "$n" >/dev/null 2>&1; then
          still_alive=1
          break
        fi
      done
      [ "$still_alive" -eq 0 ] && break
      sleep 0.1
      i=$((i + 1))
    done
    for n in "${killed_names[@]}"; do
      pids=$(_rcm_down_pgrep "$n" || true)
      if [ -n "$pids" ]; then
        # shellcheck disable=SC2086
        kill -KILL $pids 2>/dev/null || true
        printf '[down] %-12s escalated to SIGKILL: %s\n' "$n" "$(printf '%s ' $pids)"
      fi
    done
  fi

  # State cleanup: targeted --name / --group removes only those rows; full
  # down clears everything we processed. Either way, after this call the
  # state should reflect what's actually still running.
  if [ -n "$target_name" ]; then
    state_remove "$target_name"
  elif [ -n "$target_group" ]; then
    for n in "${names[@]}"; do
      state_remove "$n"
    done
  else
    state_clear
  fi
}

# Build the pgrep pattern for a session name and run pgrep with it. The
# pattern requires the name to be followed by either a space or
# end-of-cmdline, so prefix collisions (`foo` matching `foobar`) are
# rejected AND trailing flags like `--dangerously-skip-permissions` or
# `--permission-mode '<mode>'` that the launcher appends after the name
# don't break the match. The name itself is validated to reject regex
# metacharacters, so $n is safe to interpolate as-is.
#
# RCM_PGREP override: if set, the named command is run instead of pgrep
# (the rest of the argv stays the same). Used by tests to inject a stub
# that returns canned PIDs without spawning real claude processes.
# Also used by cmd_status to check liveness.
_rcm_down_pgrep() {
  local n="$1"
  "${RCM_PGREP:-pgrep}" -f "claude --remote-control ${n}( |\$)"
}

cmd_down() {
  local group="" force=0 args=("$@") names=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --name|--group)
        [ $# -ge 2 ] || { echo "rcm down: $1 requires a value" >&2; return 1; }
        if [ "$1" = --name ]; then names+=("$2"); else group="$2"; fi
        shift 2 ;;
      --force) force=1; shift ;;
      -h|--help) _cmd_down_one "$@"; return ;;
      *) echo "rcm down: unknown argument: $1" >&2; return 1 ;;
    esac
  done
  # Repeated --name: validate every name before stopping any, then run one
  # targeted down per name.
  if [ "${#names[@]}" -gt 1 ]; then
    [ -z "$group" ] || { echo 'rcm down: pass --name or --group, not both' >&2; return 1; }
    local n failed=0
    for n in "${names[@]}"; do
      validate_session_name "$n" 'rcm down: --name' || return 1
    done
    for n in "${names[@]}"; do
      if [ "$force" -eq 1 ]; then _cmd_down_one --force --name "$n" || failed=1
      else _cmd_down_one --name "$n" || failed=1; fi
    done
    return "$failed"
  fi
  _cmd_down_one "${args[@]}"
}
