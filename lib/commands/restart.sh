# `rcm restart` — terminate one or more tracked sessions then re-launch
# them from the same paths recorded in state. With no positional names,
# restarts every tracked session.
# Depends on: lib/platform.sh, lib/state.sh, lib/config.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/logs.sh,
#             lib/log.sh, lib/commands/down.sh (cmd_down).
cmd_restart() {
  require_platform_any wsl mac || return 1

  local requested=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) RCM_DRY_RUN=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm restart [--dry-run] [<name>...]
  Terminate and re-launch tracked sessions, reusing each session's
  recorded path. With no <name>... arguments, restarts every session in
  the state file. Names are the canonical (post-suffix) names shown by
  `rcm status` / `rcm list`.
  --dry-run   Skip the actual kill + launch; print what would happen.
EOF
        return 0 ;;
      -*)
        echo "rcm restart: unknown flag: $1" >&2
        return 1 ;;
      *)
        requested+=("$1")
        shift ;;
    esac
  done

  # Determine the target names.
  local names=()
  if [ "${#requested[@]}" -gt 0 ]; then
    local r
    for r in "${requested[@]}"; do
      validate_session_name "$r" "rcm restart: name" || return 1
      if ! state_has_name "$r"; then
        echo "rcm restart: '$r' is not in the state file (use \`rcm status\` to list)" >&2
        return 1
      fi
      names+=("$r")
    done
  else
    while IFS= read -r n; do
      [ -n "$n" ] && names+=("$n")
    done < <(state_names)
    if [ "${#names[@]}" -eq 0 ]; then
      echo "rcm restart: no tracked sessions (state file empty)"
      return 0
    fi
    # Defense-in-depth — same as cmd_down/cmd_status: a hand-edited state
    # file must not slip a regex metachar into pgrep down the line.
    local m
    for m in "${names[@]}"; do
      validate_session_name "$m" "rcm restart: state file name" || return 1
    done
  fi

  # Collect (name, path) pairs from state. Each path must still exist on
  # disk; otherwise a relaunch would silently spawn `cd` into a missing
  # directory. Build the TSV row stream up-front so we can launch
  # everything in a single wt.exe call after the downs.
  #
  # Use `cut -s -f2`: -s suppresses lines without the TAB delimiter, so a
  # malformed state row (single column) yields empty $p rather than the
  # whole line — preserves the intended "no path recorded" diagnostic.
  local pairs=() n row p
  for n in "${names[@]}"; do
    row=$(state_read | awk -F'\t' -v t="$n" '$1 == t {print; exit}')
    p=$(printf '%s' "$row" | cut -s -f2)
    if [ -z "$p" ]; then
      echo "rcm restart: '$n' has no path recorded in state" >&2
      return 1
    fi
    if [ ! -d "$p" ]; then
      echo "rcm restart: '$n' path '$p' is missing on disk" >&2
      return 1
    fi
    pairs+=("$n"$'\t'"$p")
  done

  # Phase 1: take down each session. In dry-run we MUST skip this — the
  # real cmd_down doesn't honor RCM_DRY_RUN and would SIGTERM + state_remove
  # the live sessions, leaving the user worse off than before. Instead
  # print what would have been killed.
  if [ "${RCM_DRY_RUN:-}" = "1" ]; then
    for n in "${names[@]}"; do
      printf '[restart] would down: %s\n' "$n"
    done
  else
    # Continue on individual cmd_down failure so a transient error on one
    # session doesn't strand the others half-killed. Collect failures and
    # bail at the end with a clear list.
    local failed_downs=()
    for n in "${names[@]}"; do
      if ! cmd_down --name "$n"; then
        failed_downs+=("$n")
      fi
    done
    if [ "${#failed_downs[@]}" -gt 0 ]; then
      echo "rcm restart: cmd_down failed for: ${failed_downs[*]}" >&2
      echo "rcm restart: aborting before relaunch; surviving sessions may need manual cleanup" >&2
      return 1
    fi
  fi

  # Phase 2: re-launch all sessions in a single wt.exe invocation.
  local config_path distro claude_flags logs_dir
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  distro="$(config_distro "$config_path")"
  claude_flags="$(build_claude_flags "$config_path")" || return 1
  logs_dir="$(rcm_logs_dir_validated)" || return 1
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    mkdir -p "$logs_dir"
  fi

  log_launch "${#pairs[@]}"
  printf '%s\n' "${pairs[@]}" | launch_dispatch "$distro" "$claude_flags" "$logs_dir"

  # Phase 3: re-record state.
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local pair
    for pair in "${pairs[@]}"; do
      n=$(printf '%s' "$pair" | cut -s -f1)
      p=$(printf '%s' "$pair" | cut -s -f2)
      state_append "$n" "$p"
    done
  fi
}
