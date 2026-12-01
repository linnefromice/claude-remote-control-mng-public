# `rcm spot` — ad-hoc launch of a single `claude --remote-control` tab.
# Depends on: lib/platform.sh, lib/config.sh, lib/launcher.sh
#             (build_claude_flags), lib/launcher-tmux.sh (launch_dispatch),
#             lib/state.sh, lib/log.sh.
cmd_spot() {
  require_platform_any wsl mac || return 1

  local name="" path="" force=0 group=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'EOF'
usage: rcm spot [--force] [--dry-run] [--group G] <name> <path>
  Launch a single ad-hoc `claude --remote-control <name>` tab for <path>.
  <path> may be absolute or relative to defaults.base_path in the config.
  --force     Replace the state row for <name> if it already exists.
  --group G   Record the session under group G (see rcm down --group).
  --dry-run   Print the wt.exe command without launching or updating state
              (equivalent to RCM_DRY_RUN=1).
EOF
        return 0
        ;;
      --force) force=1; shift ;;
      --group)
        if [ $# -lt 2 ]; then
          echo "rcm spot: --group requires a value" >&2
          return 1
        fi
        group="$2"; shift 2 ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      -*)
        echo "rcm spot: unknown flag: $1" >&2
        return 1
        ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        elif [ -z "$path" ]; then
          path="$1"
        else
          echo "rcm spot: unexpected extra argument: $1" >&2
          return 1
        fi
        shift
        ;;
    esac
  done

  if [ -z "$name" ] || [ -z "$path" ]; then
    echo "rcm spot: <name> and <path> are required" >&2
    echo "usage: rcm spot [--force] <name> <path>" >&2
    return 1
  fi

  validate_session_name "$name" "rcm spot: name" || return 1
  if [ -n "$group" ]; then
    validate_session_name "$group" "rcm spot: --group" || return 1
  fi
  validate_session_path "$path" "rcm spot: path" || return 1

  local config_path distro base_path suffix
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  distro="$(config_distro "$config_path")"
  # Read base_path through a friendlier error path than letting jq's stderr
  # leak under `set -e`.
  if ! base_path=$(jq -r '.defaults.base_path // ""' "$config_path" 2>/dev/null); then
    echo "rcm spot: failed to read $config_path (invalid JSON?)" >&2
    return 1
  fi
  base_path="${base_path%/}"

  # Apply the machine-identifier suffix (if any) so spot-launched sessions
  # are namespaced the same way config-driven workspaces are. User gives the
  # bare name; the rest of rcm (state file, pgrep, wt title, Recents list)
  # sees the suffixed identity.
  suffix="$(config_name_suffix "$config_path")"
  if [ -n "$suffix" ]; then
    validate_session_name "$suffix" "defaults.name_suffix" || return 1
    # Refuse names already ending in `-<suffix>` so we don't silently
    # double-suffix (e.g. `rcm spot adhoc-dev ...` would otherwise produce
    # `adhoc-dev-dev`). User must pass the bare base name.
    case "$name" in
      *"-$suffix")
        echo "rcm spot: name '$name' already ends in '-$suffix'; pass the bare base name (rcm appends the suffix)" >&2
        return 1 ;;
    esac
    name="${name}-${suffix}"
  fi

  # Reject paths we can't safely resolve. cmd_spot does not perform shell
  # expansion (no tilde, no realpath), so `~/foo` or `./foo` would otherwise
  # be silently concatenated onto base_path and produce a nonsense path.
  # `~`*) covers `~`, `~/foo`, `~foo`, and `~user/...`. `.` and `..` are
  # listed explicitly because the slash-trailing patterns below don't match
  # bare segments.
  case "$path" in
    '.'|'..'|'~'*|'./'*|'../'*|*'/../'*|*'/./'*|*'/..'|*'/.')
      echo "rcm spot: path '$path' must be absolute or a plain relative path under base_path (no ~, ., or .. segments)" >&2
      return 1 ;;
  esac

  # Resolve relative paths against base_path.
  local resolved
  case "$path" in
    /*) resolved="$path" ;;
    *)
      if [ -z "$base_path" ]; then
        echo "rcm spot: relative path '$path' requires defaults.base_path in $config_path" >&2
        return 1
      fi
      resolved="$base_path/$path"
      ;;
  esac

  if [ ! -d "$resolved" ]; then
    echo "rcm spot: path not found: $resolved" >&2
    return 1
  fi
  if [ ! -d "$resolved/.git" ]; then
    echo "rcm spot: not a git repository: $resolved" >&2
    return 1
  fi

  # Uniqueness check against existing state — mirrors the duplicate-name
  # invariant load_config enforces for the JSON config.
  if [ "${RCM_DRY_RUN:-}" != "1" ] && [ "$force" -ne 1 ]; then
    if state_has_name "$name"; then
      echo "rcm spot: name '$name' is already tracked in state; pass --force to replace or run \`rcm down --name $name\` first" >&2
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
  printf '%s\t%s\n' "$name" "$resolved" | launch_dispatch "$distro" "$claude_flags" "$logs_dir"

  if [ "${RCM_DRY_RUN:-}" != "1" ]; then
    # --force semantics: drop any existing row for $name before appending.
    state_remove "$name"
    state_append "$name" "$resolved" "$group"
  fi
}
