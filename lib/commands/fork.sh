# `rcm fork` — launch an additional `claude --remote-control` tab for a
# workspace that's already in the config. Useful when you want a
# parallel session on the same repo (e.g. one for implementation, a
# second for read-only investigation).
#
# Naming: <workspace>-<suffix>-<tag>
#   - Aligns visually with the primary session <workspace>-<suffix>.
#   - <tag> auto-numbers (starting at 2) if not supplied; otherwise the
#     user-supplied identifier is used verbatim.
#
# Depends on: lib/platform.sh, lib/config.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/state.sh,
#             lib/log.sh, lib/logs.sh.
cmd_fork() {
  require_platform_any wsl mac || return 1

  local name="" tag="" force=0 group=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --force) force=1; shift ;;
      --group)
        if [ $# -lt 2 ]; then
          echo "rcm fork: --group requires a value" >&2
          return 1
        fi
        group="$2"; shift 2 ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      -h|--help)
        cat <<'EOF'
usage: rcm fork [--force] [--dry-run] [--group G] <workspace> [<tag>]
  Launch an additional claude --remote-control tab for a configured
  workspace. The new session name is `<workspace>-<suffix>-<tag>`
  (auto-numbered starting at 2 when <tag> is omitted).
  --force     Replace the existing session with this name if one exists.
  --dry-run   Print the wt.exe command without launching or updating state.
  --group G   Record the session under group G (see rcm down --group).
EOF
        return 0 ;;
      -*)
        echo "rcm fork: unknown flag: $1" >&2
        return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        elif [ -z "$tag" ]; then
          tag="$1"
        else
          echo "rcm fork: unexpected extra argument: $1" >&2
          return 1
        fi
        shift ;;
    esac
  done

  if [ -z "$name" ]; then
    echo "rcm fork: <workspace> is required" >&2
    echo "usage: rcm fork [--force] [--dry-run] <workspace> [<tag>]" >&2
    return 1
  fi

  validate_session_name "$name" "rcm fork: workspace name" || return 1
  if [ -n "$group" ]; then
    validate_session_name "$group" "rcm fork: --group" || return 1
  fi
  if [ -n "$tag" ]; then
    validate_session_name "$tag" "rcm fork: tag" || return 1
  fi

  local config_path tsv distro suffix
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  tsv="$(load_config "$config_path")"
  distro="$(config_distro "$config_path")"
  suffix="$(config_name_suffix "$config_path")"
  # load_config already validates the suffix when emitting TSV, but
  # validate again locally as defense-in-depth (matches cmd_spot's
  # belt-and-suspenders check). If load_config's contract ever changes,
  # this catches the leak before the suffix reaches pgrep / wt titles.
  if [ -n "$suffix" ]; then
    validate_session_name "$suffix" "defaults.name_suffix" || return 1
  fi

  # The user passes the bare workspace name (same convention as `rcm up
  # <name>` and `rcm spot`). Reject an already-suffixed input so the
  # final name doesn't end up doubled.
  local base_full
  if [ -n "$suffix" ]; then
    case "$name" in
      *"-$suffix")
        echo "rcm fork: workspace name '$name' already ends in '-$suffix'; pass the bare base name" >&2
        return 1 ;;
    esac
    base_full="${name}-${suffix}"
  else
    base_full="$name"
  fi

  # Resolve the workspace path from the config (post-suffix TSV). awk's
  # `exit` after the first match makes the contract explicit so a future
  # weakening of load_config's uniqueness invariant doesn't leak a
  # multi-row $row blob into the path validation below.
  local row workspace_path
  row=$(echo "$tsv" | awk -F'\t' -v t="$base_full" '$1 == t { print; exit }')
  if [ -z "$row" ]; then
    echo "rcm fork: '$name' is not in the active config" >&2
    return 1
  fi
  workspace_path=$(printf '%s' "$row" | cut -s -f2)
  if [ -z "$workspace_path" ]; then
    echo "rcm fork: '$name' has no path recorded in config" >&2
    return 1
  fi
  if [ ! -d "$workspace_path" ]; then
    echo "rcm fork: '$name' path '$workspace_path' is missing on disk" >&2
    return 1
  fi
  if [ ! -d "$workspace_path/.git" ]; then
    echo "rcm fork: '$name' path '$workspace_path' is not a git repository" >&2
    return 1
  fi

  # If no tag was supplied, find the smallest free integer ≥ 2 such that
  # `<base_full>-<n>` is neither tracked in state NOR a name defined in
  # the active config. Start at 2 to leave 1 implicit (the primary
  # `<workspace>-<suffix>` session is the conceptual "1"). The config
  # check prevents a collision with e.g. a workspace explicitly named
  # `clean-2` when the user runs `rcm fork clean`.
  if [ -z "$tag" ]; then
    local n=2 candidate
    while :; do
      candidate="${base_full}-${n}"
      if ! state_has_name "$candidate" \
         && [ -z "$(echo "$tsv" | awk -F'\t' -v t="$candidate" '$1 == t { print; exit }')" ]; then
        break
      fi
      n=$((n + 1))
    done
    tag="$n"
  fi

  local full_name="${base_full}-${tag}"
  # Re-validate after concatenation — defense-in-depth and a nicer
  # diagnostic if the user picks a weird tag.
  validate_session_name "$full_name" "rcm fork: resulting session name" || return 1

  # Uniqueness check. Run BEFORE the dry-run gate so `rcm fork --dry-run`
  # faithfully reports the conflict the real invocation would hit. This
  # also matches the auto-number path's behavior, which always consults
  # state.
  if [ "$force" -ne 1 ]; then
    if state_has_name "$full_name"; then
      echo "rcm fork: session '$full_name' is already tracked; pass --force to replace or use a different tag" >&2
      return 1
    fi
  fi

  local claude_flags logs_dir
  claude_flags="$(build_claude_flags "$config_path")" || return 1
  logs_dir="$(rcm_logs_dir_validated)" || return 1
  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    mkdir -p "$logs_dir"
  fi

  log_launch 1
  printf '%s\t%s\n' "$full_name" "$workspace_path" | launch_dispatch "$distro" "$claude_flags" "$logs_dir"

  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    # --force semantics: drop any existing row before appending.
    state_remove "$full_name"
    state_append "$full_name" "$workspace_path" "$group"
  fi
}
