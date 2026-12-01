# `rcm restart` — terminate one or more tracked sessions then re-launch
# them from the same paths recorded in state. With no positional names,
# restarts every tracked session.
# Depends on: lib/platform.sh, lib/state.sh, lib/config.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/logs.sh,
#             lib/log.sh, lib/commands/down.sh (cmd_down).
cmd_restart() {
  require_platform_any wsl mac || return 1

  local requested=() resume=0 force=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) RCM_DRY_RUN=1; shift ;;
      --resume) resume=1; shift ;;
      --force) force=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm restart [--dry-run] [--resume [--force]] [<name>...]
  Terminate and re-launch tracked sessions, reusing each session's
  recorded path. With no <name>... arguments, restarts every session in
  the state file. Names are the canonical (post-suffix) names shown by
  `rcm status` / `rcm list`.
  --dry-run   Skip the actual kill + launch; print what would happen.
  --resume    tmux backend only (mac, or wsl with the tmux backend). After
              the relaunch, wait for Remote Control to come up and hand the
              session back its previous claude conversation by typing
              `/resume <uuid>` into its tmux window. The uuid comes from the
              sidecar recorded by an earlier --resume, else from the newest
              transcript in claude's project dir for that path.
  --force     With --resume, resume even when the conversation is not
              parked on a completed turn (the in-flight turn is lost).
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

  # --resume drives claude through `tmux send-keys`, which only exists under
  # the tmux backend. The wt backend opens Windows Terminal tabs and has no
  # way to inject keystrokes, so refuse rather than silently skipping resume.
  if [ "$resume" -eq 1 ] && [ "$(rcm_backend)" != "tmux" ]; then
    echo "rcm restart: --resume needs the tmux backend (no keystroke path on the wt backend)" >&2
    return 1
  fi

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
  local -A groups=()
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
    groups["$n"]="$(printf '%s' "$row" | cut -s -f4)"
  done

  # Phase 0 (--resume only): resolve each session's conversation uuid and
  # refuse to resume anything that is not parked on a completed turn. Runs
  # before the downs so a refusal leaves every session untouched.
  declare -A resume_uuid_of=()
  if [ "$resume" -eq 1 ]; then
    local pair rn rp uuid tfile reason
    for pair in "${pairs[@]}"; do
      rn=$(printf '%s' "$pair" | cut -s -f1)
      rp=$(printf '%s' "$pair" | cut -s -f2)
      if ! uuid="$(resume_uuid_load "$rn")"; then
        # Bootstrap (no sidecar yet) picks the newest transcript, which is
        # only unambiguous while ONE tracked session owns the path. `rcm
        # fork` breaks that: the fork and its primary write into the same
        # ~/.claude/projects/<slug>/ dir, so the newest file may belong to
        # either. Refuse rather than inject the wrong conversation.
        local sharers
        sharers=$(state_read | awk -F'\t' -v p="$rp" '$2 == p { n++ } END { print n+0 }')
        if [ "$sharers" -gt 1 ]; then
          echo "rcm restart: '$rn' and $((sharers - 1)) other tracked session(s) share the path '$rp'," >&2
          echo "rcm restart: so the newest transcript is ambiguous. Record the conversation id in" >&2
          echo "rcm restart:   $(rcm_resume_file "$rn")" >&2
          echo "rcm restart: (one line, the uuid) and re-run." >&2
          return 1
        fi
        if ! uuid="$(resume_newest_uuid "$rp")"; then
          echo "rcm restart: no claude transcript for '$rn' under $(resume_transcript_dir "$rp")" >&2
          return 1
        fi
      fi
      tfile="$(resume_transcript_dir "$rp")/${uuid}.jsonl"
      reason="$(resume_last_stop_reason "$tfile")"
      if [ "$reason" != "end_turn" ] && [ "$force" -eq 0 ]; then
        echo "rcm restart: '$rn' is not parked on a completed turn (last stop_reason: $reason)" >&2
        echo "rcm restart: resuming now would drop the in-flight turn; pass --force to do it anyway" >&2
        return 1
      fi
      resume_uuid_of["$rn"]="$uuid"
    done
  fi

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

  # Baseline each log before relaunch so the resume wait only inspects
  # bytes the NEW session appends (the log file is reused across restarts).
  declare -A resume_baseline=()
  if [ "$resume" -eq 1 ] && [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local bpair bname
    for bpair in "${pairs[@]}"; do
      bname=$(printf '%s' "$bpair" | cut -s -f1)
      resume_baseline["$bname"]="$(health_log_size "$(rcm_log_file "$bname")")"
    done
  fi

  log_launch "${#pairs[@]}"
  printf '%s\n' "${pairs[@]}" | launch_dispatch "$distro" "$claude_flags" "$logs_dir"

  # Phase 3: re-record state.
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local pair
    for pair in "${pairs[@]}"; do
      n=$(printf '%s' "$pair" | cut -s -f1)
      p=$(printf '%s' "$pair" | cut -s -f2)
      state_append "$n" "$p" "${groups[$n]:-}"
    done
  fi

  # Phase 4 (--resume only): hand each relaunched session back its previous
  # conversation.
  if [ "$resume" -eq 1 ]; then
    local rpair rname ruuid
    for rpair in "${pairs[@]}"; do
      rname=$(printf '%s' "$rpair" | cut -s -f1)
      ruuid="${resume_uuid_of[$rname]}"
      if [ "${RCM_DRY_RUN:-}" = "1" ]; then
        printf '[restart] would send /resume %s to %s\n' "$ruuid" "$rname"
        continue
      fi
      # Keystrokes sent before claude's TUI is up are dropped, so wait for
      # the same `active` marker `rcm up --verify` waits on.
      if ! health_wait_active "$rname" 20 1 "${resume_baseline[$rname]:-0}"; then
        echo "rcm restart: '$rname' never reported Remote Control active; skipped /resume $ruuid" >&2
        continue
      fi
      if resume_send "$rname" "$ruuid"; then
        printf '[restart] %-32s resumed %s\n' "$rname" "$ruuid"
        # Pin the uuid now that it is confirmed, so later restarts skip the
        # ambiguous newest-transcript bootstrap.
        resume_uuid_save "$rname" "$ruuid"
      else
        echo "rcm restart: failed to send /resume to '$rname'" >&2
      fi
    done
  fi
}
