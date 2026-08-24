# `rcm up` — launch claude --remote-control tabs for the configured (or
# named) workspaces.
# Depends on: lib/platform.sh, lib/config.sh, lib/sync.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/state.sh, lib/log.sh.
cmd_up() {
  require_platform_any wsl mac || return 1

  local skip_sync=0
  local verify=0
  # Health-check knobs. Env vars provide defaults (handy for tests);
  # explicit flags override them.
  local verify_timeout="${RCM_HEALTH_TIMEOUT:-20}"
  local verify_poll="${RCM_HEALTH_POLL:-1}"
  local verify_retry="${RCM_HEALTH_RETRY:-1}"
  local requested=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-sync) skip_sync=1; shift ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      --verify) verify=1; shift ;;
      --retry)
        if [ $# -lt 2 ]; then
          echo "rcm up: --retry requires a value" >&2
          return 1
        fi
        verify=1; verify_retry="$2"; shift 2 ;;
      --timeout)
        if [ $# -lt 2 ]; then
          echo "rcm up: --timeout requires a value" >&2
          return 1
        fi
        verify=1; verify_timeout="$2"; shift 2 ;;
      --poll)
        if [ $# -lt 2 ]; then
          echo "rcm up: --poll requires a value" >&2
          return 1
        fi
        verify=1; verify_poll="$2"; shift 2 ;;
      -h|--help)
        cat <<'EOF'
usage: rcm up [--no-sync] [--dry-run] [--verify] [--retry N]
              [--timeout S] [--poll S] [<name>...]
  --no-sync   Skip the `git sync` step before launching tabs.
  --dry-run   Print the launch command (wt.exe on WSL, tmux on macOS)
              without launching tabs or
              touching the state file. Equivalent to setting RCM_DRY_RUN=1
              (the env var is still respected).
  --verify    After launching, wait for each session's log to report
              `Remote Control active`, and `rcm reset` any that don't
              within --timeout. Implied by --retry/--timeout/--poll.
              NOTE: this only confirms claude STARTED and began its local
              remote-control handshake. A session whose log says
              `active` but is stale on the cloud side cannot be detected
              from the log — recover those with a manual `rcm reset`.
  --retry N   Max number of `rcm reset` attempts per unhealthy session
              (default 1). Implies --verify.
  --timeout S Seconds to wait for `active` per attempt (default 20).
  --poll S    Log poll interval in seconds (default 1).
  <name>      One or more workspace names from the config (bare, without
              the defaults.name_suffix). When given, only those workspaces
              are launched; otherwise the full configured set is used.
EOF
        return 0
        ;;
      -*)
        echo "rcm up: unknown flag: $1" >&2
        return 1
        ;;
      *)
        requested+=("$1")
        shift
        ;;
    esac
  done

  # Validate the numeric knobs once, up-front, so a bad value fails before
  # we launch anything rather than mid-verification.
  if [ "$verify" -eq 1 ]; then
    local _k
    for _k in "$verify_timeout" "$verify_poll" "$verify_retry"; do
      case "$_k" in
        ''|*[!0-9]*)
          echo "rcm up: --timeout/--poll/--retry expect non-negative integers (got '$_k')" >&2
          return 1 ;;
      esac
    done
  fi


  local config_path tsv distro suffix
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  tsv="$(load_config "$config_path")"
  distro="$(config_distro "$config_path")"
  suffix="$(config_name_suffix "$config_path")"

  local explicit_request=0
  # If positional names were given, validate them and filter the workspace
  # list. Match against the post-suffix names emitted by load_config (i.e.
  # `<base>-<suffix>`). User passes the BARE base name (same convention as
  # `rcm spot`); the suffix is appended internally.
  if [ "${#requested[@]}" -gt 0 ]; then
    explicit_request=1
    local r want_names=()
    for r in "${requested[@]}"; do
      validate_session_name "$r" "rcm up: name" || return 1
      if [ -n "$suffix" ]; then
        case "$r" in
          *"-$suffix")
            echo "rcm up: name '$r' already ends in '-$suffix'; pass the bare base name" >&2
            return 1 ;;
        esac
        want_names+=("${r}-${suffix}")
      else
        want_names+=("$r")
      fi
    done
    # Reject duplicate names — otherwise we'd launch the same workspace
    # twice and write a duplicate state row.
    local seen=""
    for w in "${want_names[@]}"; do
      case "$seen" in
        *"|$w|"*)
          echo "rcm up: '$w' specified more than once" >&2
          return 1 ;;
      esac
      seen+="|$w|"
    done
    # Verify each requested name is present in the (post-suffix) config tsv.
    local w found_tsv=""
    for w in "${want_names[@]}"; do
      local row
      row=$(echo "$tsv" | awk -F'\t' -v t="$w" '$1 == t')
      if [ -z "$row" ]; then
        echo "rcm up: '$w' is not in the active config" >&2
        return 1
      fi
      found_tsv+="$row"$'\n'
    done
    tsv="${found_tsv%$'\n'}"
  fi

  if [ "$skip_sync" -eq 1 ]; then
    echo "[launch] skipping sync (--no-sync)"
  else
    echo "$tsv" | sync_all
  fi

  # Only launch tabs for workspaces whose path exists and is a git repo.
  # Skipped workspaces (missing path / not a git repo) must not get tabs.
  local launchable name path skipped
  launchable=$(echo "$tsv" | while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    if [ -d "$path" ] && [ -d "$path/.git" ]; then
      printf '%s\t%s\n' "$name" "$path"
    fi
  done)

  # When the user explicitly named workspaces but one or more were dropped
  # from launchable (missing path / not a git repo), surface that as an
  # error — silent success would mislead any wrapper script that asked
  # rcm to launch a specific set.
  if [ "$explicit_request" -eq 1 ]; then
    skipped=$(echo "$tsv" | while IFS=$'\t' read -r name path || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      if [ ! -d "$path" ] || [ ! -d "$path/.git" ]; then
        printf '%s\n' "$name"
      fi
    done)
    if [ -n "$skipped" ]; then
      while IFS= read -r name; do
        [ -z "$name" ] && continue
        echo "rcm up: '$name' was requested but cannot be launched (missing path or not a git repo)" >&2
      done <<< "$skipped"
      return 1
    fi
  fi

  if [ -z "$launchable" ]; then
    echo "rcm: no launchable workspaces (all were skipped)" >&2
    return 0
  fi

  local count claude_flags logs_dir
  count=$(printf '%s\n' "$launchable" | grep -c $'\t' || true)
  claude_flags="$(build_claude_flags "$config_path")" || return 1
  logs_dir="$(rcm_logs_dir_validated)" || return 1
  # Ensure the logs dir exists before the launched session tries to write
  # its log into it. mkdir -p is a no-op when it's already there.
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    mkdir -p "$logs_dir"
  fi

  # When verifying, record each log's current size BEFORE launch. Logs are
  # captured with `script --append`, so they retain the previous run's
  # `Remote Control active`; the baseline lets verify ignore that stale
  # marker and only inspect output from this run.
  local -A verify_baseline=()
  if [ "$verify" -eq 1 ] && [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local _vn _vp
    while IFS=$'\t' read -r _vn _vp || [ -n "$_vn" ]; do
      [ -z "$_vn" ] && continue
      verify_baseline["$_vn"]="$(health_log_size "$(rcm_log_file "$_vn")")"
    done <<< "$launchable"
  fi

  log_launch "$count"
  printf '%s\n' "$launchable" | launch_dispatch "$distro" "$claude_flags" "$logs_dir"

  # Merge into the state file: remove any pre-existing rows whose name is in
  # this batch (so re-running `rcm up` refreshes those entries) then append
  # the new rows. Rows for unrelated names — e.g. previous `rcm spot` ad-hoc
  # sessions — are preserved so `rcm down` can still reach them.
  #
  # When defaults.name_suffix is set, the emitted names look like
  # `<base>-<suffix>`. To make turning the suffix on/off (or changing its
  # value) clean, we ALSO remove the bare base name and any other-suffixed
  # variant we can derive: the canonical batch name has the form
  # `<base>-<suffix>` so we strip the trailing `-<suffix>` if present.
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    while IFS=$'\t' read -r name path || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      state_remove "$name"
      if [ -n "$suffix" ]; then
        # Try the bare name (without our suffix) too, for migration cases.
        local bare="${name%-$suffix}"
        if [ "$bare" != "$name" ]; then
          state_remove "$bare"
        fi
      fi
    done <<< "$launchable"
    printf '%s\n' "$launchable" | state_append_batch
  fi

  # Post-launch verification + auto-retry (opt-in via --verify). Skipped
  # entirely in dry-run (no tabs were opened). Waits for each launched
  # session's log to report the remote-control active marker (`/rc active`,
  # or `Remote Control active` on older claude builds); any that don't
  # within the timeout are `rcm reset` and re-checked, up to --retry times.
  if [ "$verify" -eq 1 ] && [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local verify_names=()
    while IFS=$'\t' read -r name path || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      verify_names+=("$name")
    done <<< "$launchable"

    echo "[verify] waiting up to ${verify_timeout}s for Remote Control to come up..."
    local attempt=0 pending=("${verify_names[@]}")
    while [ "${#pending[@]}" -gt 0 ]; do
      # Poll every still-pending session's log in one loop (round-robin) so
      # total wait is ~timeout, not timeout*N. Only inspect bytes appended
      # since each session's pre-launch baseline.
      local wait_start=$SECONDS
      while [ "${#pending[@]}" -gt 0 ]; do
        local still=() n state
        for n in "${pending[@]}"; do
          state="$(health_log_state "$(rcm_log_file "$n")" "${verify_baseline[$n]:-0}")"
          [ "$state" = "active" ] && continue
          # Auto-answer the folder-trust prompt if detected (pre_trust_folder
          # normally prevents it, but this catches edge cases / future changes).
          if [ "$(detect_platform)" = "mac" ] && \
             health_log_has_trust_prompt "$(rcm_log_file "$n")" "${verify_baseline[$n]:-0}"; then
            rcm_tmux send-keys -t "$(rcm_tmux_session):$n" "" Enter 2>/dev/null || true
          fi
          still+=("$n")
        done
        if [ "${#still[@]}" -gt 0 ]; then
          pending=("${still[@]}")
        else
          pending=()
          break
        fi
        [ $((SECONDS - wait_start)) -ge "$verify_timeout" ] && break
        sleep "$verify_poll"
      done

      [ "${#pending[@]}" -eq 0 ] && break
      if [ "$attempt" -ge "$verify_retry" ]; then
        break
      fi
      attempt=$((attempt + 1))
      echo "[verify] ${#pending[@]} session(s) not active; reset attempt ${attempt}/${verify_retry}..."
      for n in "${pending[@]}"; do
        cmd_reset "$n" || echo "rcm up: reset of '$n' failed during verify" >&2
      done
    done

    # Summary: every launched session reported active|FAILED.
    local failed=0
    for name in "${verify_names[@]}"; do
      local is_pending=0
      if [ "${#pending[@]}" -gt 0 ]; then
        local p
        for p in "${pending[@]}"; do
          [ "$p" = "$name" ] && { is_pending=1; break; }
        done
      fi
      if [ "$is_pending" -eq 1 ]; then
        # Re-read the state so the summary can say WHY. `failed` (remote
        # control dropped) calls for a different fix than no marker at all,
        # and the previous code reported both as "no Remote Control active".
        log_health "$name" \
          "$(health_log_state "$(rcm_log_file "$name")" "${verify_baseline[$name]:-0}")" \
          "$verify_timeout" "$attempt"
        failed=1
      else
        log_health "$name" active
      fi
    done
    if [ "$failed" -eq 1 ]; then
      return 1
    fi
  fi
}
