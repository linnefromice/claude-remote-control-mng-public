# `rcm up` — launch claude --remote-control tabs for the configured (or
# named) workspaces.
# Depends on: lib/platform.sh, lib/config.sh, lib/sync.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/state.sh, lib/log.sh, lib/commands/down.sh (_rcm_down_pgrep).
cmd_up() {
  require_platform_any wsl mac || return 1

  local skip_sync=0
  local verify=0
  local group=""
  # Health-check knobs. Env vars provide defaults (handy for tests);
  # explicit flags override them.
  local verify_timeout="${RCM_HEALTH_TIMEOUT:-20}"
  local verify_poll="${RCM_HEALTH_POLL:-1}"
  local verify_retry="${RCM_HEALTH_RETRY:-1}"
  local requested=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-sync) skip_sync=1; shift ;;
      --no-view) export RCM_NO_VIEW=1; shift ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      --verify) verify=1; shift ;;
      --group)
        if [ $# -lt 2 ]; then
          echo "rcm up: --group requires a value" >&2
          return 1
        fi
        group="$2"; shift 2 ;;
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
              [--timeout S] [--poll S] [--group G] [--no-view] [<name>...]
  --no-sync   Skip the `git sync` step before launching tabs.
  --no-view   WSL tmux backend only: launch the sessions in tmux but do NOT
              open Windows Terminal viewer tabs for them (handy when driving
              everything from the phone). Same as RCM_NO_VIEW=1. No effect on
              the wt backend or on mac.
  --dry-run   Print the wt.exe command line without launching tabs or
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
  --group G   Record the launched sessions under group G, so they can be
              stopped together later with `rcm down --group G`.
  <name>      One or more workspace names from the config (bare, without
              the defaults.name_suffix). When given, only those workspaces
              are launched; otherwise the full configured set is used.
              `<org>/<repo>` or a GitHub URL also works: it resolves to the
              configured workspace at <base_path>/<org>/<repo>. An unknown
              name prints close matches from the config and from repos on
              disk, with the command to launch each.
  Workspaces whose claude is already running are skipped; use
  `rcm restart` or `rcm reset` to relaunch them.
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

  if [ -n "$group" ]; then
    validate_session_name "$group" "rcm up: --group" || return 1
  fi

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
      # `org/repo` or a GitHub URL: map it to the configured workspace at
      # <base_path>/<org>/<repo>, or explain how to add it.
      case "$r" in
        */*)
          r="$(_up_resolve_ref "$r" "$config_path" "$tsv" "$suffix")" || return 1 ;;
      esac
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
        if [ -n "$suffix" ]; then
          _up_suggest "${w%-"$suffix"}" "$config_path" "$tsv" "$suffix" >&2
        else
          _up_suggest "$w" "$config_path" "$tsv" "$suffix" >&2
        fi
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

  # Only launch workspaces whose path exists and is a git repo.
  local launchable="" name path skipped=""
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    if [ -d "$path" ] && [ -d "$path/.git" ]; then
      launchable+="$name"$'\t'"$path"$'\n'
    elif [ "$explicit_request" -eq 1 ]; then
      skipped+="$name"$'\n'
    fi
  done <<< "$tsv"
  launchable="${launchable%$'\n'}"
  skipped="${skipped%$'\n'}"

  # When the user explicitly named workspaces but one or more were dropped
  # from launchable (missing path / not a git repo), surface that as an
  # error — silent success would mislead any wrapper script that asked
  # rcm to launch a specific set.
  if [ -n "$skipped" ]; then
    while IFS= read -r name; do
      [ -z "$name" ] && continue
      echo "rcm up: '$name' was requested but cannot be launched (missing path or not a git repo)" >&2
    done <<< "$skipped"
    return 1
  fi

  if [ -z "$launchable" ]; then
    echo "rcm: no launchable workspaces (all were skipped)" >&2
    return 0
  fi

  # Leave workspaces whose claude is already running alone. Launching again
  # would start a second claude on the same name and a duplicate state row;
  # relaunching on purpose is what `rcm restart` / `rcm reset` are for.
  local not_running=""
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    if _rcm_down_pgrep "$name" >/dev/null 2>&1; then
      echo "[launch] skipping $name (already running; use rcm restart or rcm reset to relaunch)"
    else
      not_running+="$name"$'\t'"$path"$'\n'
    fi
  done <<< "$launchable"
  launchable="${not_running%$'\n'}"
  if [ -z "$launchable" ]; then
    echo "[launch] nothing to launch (every requested workspace is already running)"
    return 0
  fi

  local count claude_flags logs_dir
  count=$(printf '%s\n' "$launchable" | grep -c $'\t' || true)
  claude_flags="$(build_claude_flags "$config_path")" || return 1
  logs_dir="$(rcm_logs_dir_validated)" || return 1
  # Ensure the logs dir exists before the launched bash tries to tee into
  # it. mkdir -p is a no-op when it's already there.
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
    printf '%s\n' "$launchable" | state_append_batch "$group"
  fi

  # Post-launch verification + auto-retry (opt-in via --verify). Skipped
  # entirely in dry-run (no tabs were opened). Waits for each launched
  # session's log to report `Remote Control active`; any that don't within
  # the timeout are `rcm reset` and re-checked, up to --retry times.
  if [ "$verify" -eq 1 ] && [ "${RCM_DRY_RUN:-}" != "1" ]; then
    local verify_names=()
    while IFS=$'\t' read -r name path || [ -n "$name" ]; do
      [ -z "$name" ] && continue
      verify_names+=("$name")
    done <<< "$launchable"

    echo "[verify] waiting up to ${verify_timeout}s for Remote Control to come up..."
    # The trust auto-answer sends keystrokes, which only the tmux backend can
    # do. Resolve the backend once — not per poll — so the hot loop stays tight.
    local verify_backend
    verify_backend="$(rcm_backend)"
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
          # Needs the tmux backend to send the keys (send-keys into the window).
          if [ "$verify_backend" = "tmux" ] && \
             health_log_has_trust_prompt "$(rcm_log_file "$n")" "${verify_baseline[$n]:-0}"; then
            # The prompt's default-highlighted option is "No, exit" (verified
            # live 2026-09-04/07) — a bare Enter confirmed it and killed
            # claude, taking the tmux window down with it. Move the
            # highlight to "Yes, I trust this folder" first. Two SEPARATE
            # send-keys calls: claude's TUI needs the highlight to actually
            # move before Enter confirms it, the same reasoning as
            # resume_send in lib/resume.sh.
            rcm_tmux send-keys -t "$(rcm_tmux_window "$n")" Down 2>/dev/null || true
            rcm_tmux send-keys -t "$(rcm_tmux_window "$n")" Enter 2>/dev/null || true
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
  return 0
}

# Resolve an `<org>/<repo>` or GitHub URL request to the BARE name of the
# configured workspace whose path is <base_path>/<org>/<repo>. On a miss,
# print how to get it running and return 1.
_up_resolve_ref() {
  local ref="$1" config_path="$2" tsv="$3" suffix="$4" parsed org repo base dest name
  if ! parsed="$(_up_parse_ref "$ref")"; then
    echo "rcm up: '$ref' is neither a workspace name nor <org>/<repo>" >&2
    return 1
  fi
  IFS=$'\t' read -r org repo <<< "$parsed"
  base="$(jq -r '.defaults.base_path // ""' "$config_path")"
  dest="${base%/}/$org/$repo"
  name="$(awk -F'\t' -v p="$dest" '$2 == p { print $1; exit }' <<< "$tsv")"
  if [ -n "$name" ]; then
    [ -n "$suffix" ] && name="${name%-"$suffix"}"
    printf '%s\n' "$name"
    return 0
  fi
  echo "rcm up: $org/$repo is not in the active config" >&2
  if [ -d "$dest/.git" ]; then
    echo "  it is cloned at $dest — add it to the config's workspaces," >&2
    echo "  or launch it once without registering: rcm spot $repo $org/$repo" >&2
  else
    echo "  it is not cloned under $base either; clone it there first" >&2
  fi
  return 1
}

# Parse a GitHub reference into "<org><TAB><repo>". Accepts <org>/<repo>,
# github.com/<org>/<repo>, https://github.com/<org>/<repo>[.git] and
# git@github.com:<org>/<repo>[.git]. Returns 1 for anything else.
_up_parse_ref() {
  local ref="$1" path org repo
  case "$ref" in
    git@github.com:*)     path="${ref#git@github.com:}" ;;
    https://github.com/*) path="${ref#https://github.com/}" ;;
    github.com/*)         path="${ref#github.com/}" ;;
    *://*|git@*)          return 1 ;;
    */*)                  path="$ref" ;;
    *)                    return 1 ;;
  esac
  path="${path%/}"
  path="${path%.git}"
  case "$path" in */*) : ;; *) return 1 ;; esac
  org="${path%%/*}"
  repo="${path#*/}"
  case "$repo" in */*) return 1 ;; esac
  [ -n "$org" ] && [ -n "$repo" ] || return 1
  printf '%s\t%s\n' "$org" "$repo"
}

# Print close matches for an unknown bare name <token>: configured
# workspaces whose name contains it, and git repos under base_path whose
# directory name contains it (case-insensitive). Never launches anything —
# picking one is the caller's call.
_up_suggest() {
  local token="$1" config_path="$2" tsv="$3" suffix="$4" base hits repos lc
  lc="$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]')"
  hits="$(awk -F'\t' -v s="$suffix" '{ n = $1; if (s != "") sub("-" s "$", "", n); print n }' <<< "$tsv" \
    | awk -v t="$lc" 'index(tolower($0), t)')"
  if [ -n "$hits" ]; then
    echo "  configured workspaces matching '$token':"
    printf '    rcm up %s\n' $hits
  fi
  base="$(jq -r '.defaults.base_path // ""' "$config_path")"
  [ -n "$base" ] && [ -d "$base" ] || return 0
  # <base_path>/<org>/<repo>/.git is depth 3; going deeper would walk every
  # node_modules under base_path for a hint.
  repos="$(find "$base" -maxdepth 3 -type d -name .git -prune 2>/dev/null \
    | sed 's:/\.git$::' | awk -v t="$lc" '{ n = $0; sub(".*/", "", n); if (index(tolower(n), t)) print }' \
    | while IFS= read -r d; do
        awk -F'\t' -v p="$d" '$2 == p { found = 1 } END { exit !found }' <<< "$tsv" || echo "$d"
      done)"
  if [ -n "$repos" ]; then
    echo "  unregistered repos under $base matching '$token':"
    local d
    while IFS= read -r d; do
      printf '    rcm spot %s %s\n' "$(basename "$d")" "${d#"${base%/}"/}"
    done <<< "$repos"
  fi
}
