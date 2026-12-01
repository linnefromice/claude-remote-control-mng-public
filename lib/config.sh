# Configuration helpers (path resolution, JSON/YAML parse, validation).
# Requires bash 4+ and jq. YAML configs additionally need `yq`
# (mikefarah/yq, https://github.com/mikefarah/yq).

# Resolve the config file path.
# Order:
#   1. $RCM_CONFIG (absolute, or relative to $RCM_ROOT)
#   2. $XDG_CONFIG_HOME/rcm/workspaces.{json,yaml,yml}
#   3. $HOME/.config/rcm/workspaces.{json,yaml,yml}
# Within each fallback directory, `.json` wins on collision (for backward
# compat with existing configs); `.yaml` is tried next, then `.yml`.
# Prints the resolved absolute path on success, exits non-zero otherwise.
resolve_config_path() {
  local candidate
  if [ -n "${RCM_CONFIG:-}" ]; then
    case "$RCM_CONFIG" in
      /*) candidate="$RCM_CONFIG" ;;
      *)  candidate="${RCM_ROOT:-$PWD}/$RCM_CONFIG" ;;
    esac
    if [ -f "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
    echo "rcm: RCM_CONFIG set to '$RCM_CONFIG' but file not found at '$candidate'" >&2
    return 1
  fi

  local xdg_base="${XDG_CONFIG_HOME:-$HOME/.config}"
  local ext
  for ext in json yaml yml; do
    candidate="$xdg_base/rcm/workspaces.$ext"
    if [ -f "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done

  echo "rcm: no config found (set RCM_CONFIG in .env or create $xdg_base/rcm/workspaces.{json,yaml,yml}; see .env.example)" >&2
  return 1
}

# Normalize a config path to a JSON file path. If the input already ends in
# `.json` (or has no recognized extension), it's returned as-is. If it ends
# in `.yaml` or `.yml`, the file is converted to JSON via yq and written to
# a temp file; the temp path is cached for the rest of this invocation and
# cleaned up at script exit.
#
# Usage: json_path="$(config_normalize_to_json "$src_path")" || return 1
config_normalize_to_json() {
  local src="$1"
  case "$src" in
    *.yaml|*.yml) ;;
    *) echo "$src"; return 0 ;;
  esac

  if ! command -v yq >/dev/null 2>&1; then
    echo "rcm: YAML config '$src' requires \`yq\` (mikefarah/yq) on PATH." >&2
    echo "rcm: install with one of:" >&2
    echo "rcm:   brew install yq" >&2
    echo "rcm:   sudo snap install yq" >&2
    echo "rcm:   see https://github.com/mikefarah/yq#install" >&2
    return 1
  fi

  # Write into the parent-owned temp dir if available so the file survives
  # this subshell. Falls back to a plain mktemp when called from a context
  # that didn't set up _RCM_TMPDIR (e.g. unit tests sourcing this directly).
  # Use a unique filename in either branch so back-to-back calls within one
  # invocation don't clobber an earlier caller's output.
  # NOTE: the X's must be the LAST characters of the template. BSD (macOS)
  # mktemp only substitutes a trailing run of X's, so `config.XXXXXX.json`
  # yields a file named literally `config.XXXXXX.json` and every subsequent
  # call fails with "File exists". GNU mktemp tolerates a suffix, which is
  # why this stayed invisible on WSL. Create with a trailing-X template,
  # then rename to restore the .json extension.
  local tmp tmp_base
  if [ -n "${_RCM_TMPDIR:-}" ] && [ -d "${_RCM_TMPDIR}" ]; then
    tmp_base=$(mktemp "${_RCM_TMPDIR}/config.XXXXXX")
  else
    tmp_base=$(mktemp "${TMPDIR:-/tmp}/rcm-config.XXXXXX")
  fi
  if [ -z "$tmp_base" ] || [ ! -f "$tmp_base" ]; then
    echo "rcm: could not create a temp file for the normalized config" >&2
    return 1
  fi
  tmp="${tmp_base}.json"
  if ! mv "$tmp_base" "$tmp"; then
    echo "rcm: could not create a temp file for the normalized config" >&2
    rm -f "$tmp_base"
    return 1
  fi
  local yq_err
  if ! yq_err=$(yq -o=json "$src" 2>&1 > "$tmp"); then
    echo "rcm: failed to parse YAML config: $src" >&2
    if [ -n "$yq_err" ]; then
      printf 'rcm:   %s\n' "$yq_err" >&2
    fi
    rm -f "$tmp"
    return 1
  fi
  # Reject multi-document YAML (`---` separators). yq emits each YAML doc
  # as a separate top-level JSON value; downstream jq filters would
  # silently pull from across documents, breaking duplicate-name detection
  # and shape validation. `jq -s length` slurps the whole stream into an
  # array — we want exactly one element.
  local doc_count
  doc_count=$(jq -s 'length' "$tmp" 2>/dev/null || echo "?")
  if [ "$doc_count" != "1" ]; then
    echo "rcm: YAML config '$src' must be a single document (got $doc_count). Remove '---' separators or merge into one mapping." >&2
    rm -f "$tmp"
    return 1
  fi
  if ! jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
    echo "rcm: YAML config '$src' must be a JSON object at the top level." >&2
    rm -f "$tmp"
    return 1
  fi
  echo "$tmp"
}

# Parse and validate a config file. On success prints workspaces as TSV:
#   name<TAB>path
# one per line. Relative paths are resolved against defaults.base_path when set;
# absolute paths are emitted unchanged. On failure prints error to stderr and returns 1.
# Validate a session name. Rejects empty, shell-quote chars (' " $ ` \), TAB,
# newline, and regex metacharacters. Names flow into both the TSV state file
# and pgrep -f regex patterns; mis-handling either silently breaks rcm down.
# Usage: validate_session_name <name> [<context>]
# Returns 0 if valid; prints an error and returns 1 otherwise.
validate_session_name() {
  local name="$1" ctx="${2:-name}"
  if [ -z "$name" ]; then
    echo "rcm: $ctx must not be empty" >&2
    return 1
  fi
  case "$name" in
    *\'*|*\"*|*\$*|*\`*|*\\*)
      echo "rcm: $ctx '$name' must not contain quotes, dollar signs, backticks, or backslashes" >&2
      return 1 ;;
    *\.*|*\**|*\+*|*\?*|*\[*|*\]*|*\(*|*\)*|*\{*|*\}*|*\|*|*\^*)
      echo "rcm: $ctx '$name' must not contain regex metacharacters" >&2
      return 1 ;;
    */*)
      # Session names flow into per-name file paths (state file, log
      # file, wrapper marker file). A `/` would push the file into a
      # non-existent subdirectory and the writer would fail under
      # `set -eu`.
      echo "rcm: $ctx '$name' must not contain '/' (path separator)" >&2
      return 1 ;;
  esac
  case "$name" in
    *$'\t'*|*$'\n'*)
      echo "rcm: $ctx '$name' must not contain TAB or newline" >&2
      return 1 ;;
  esac
  return 0
}

# Validate a workspace path. Rejects empty, shell-quote chars, TAB, newline.
# Regex metachars are allowed (filesystem paths may legitimately contain `.`).
# Usage: validate_session_path <path> [<context>]
validate_session_path() {
  local path="$1" ctx="${2:-path}"
  if [ -z "$path" ]; then
    echo "rcm: $ctx must not be empty" >&2
    return 1
  fi
  case "$path" in
    *\'*|*\"*|*\$*|*\`*|*\\*)
      echo "rcm: $ctx '$path' must not contain quotes, dollar signs, backticks, or backslashes" >&2
      return 1 ;;
  esac
  case "$path" in
    *$'\t'*|*$'\n'*)
      echo "rcm: $ctx '$path' must not contain TAB or newline" >&2
      return 1 ;;
  esac
  return 0
}

load_config() {
  local file="$1"

  # Validate JSON shape and required fields with jq
  local errors
  errors=$(jq -r '
    if type != "object" then
      "config must be a JSON object"
    elif (.workspaces // null) == null then
      "missing required key \"workspaces\""
    elif (.workspaces | type) != "array" then
      "\"workspaces\" must be an array"
    elif (.workspaces | length) == 0 then
      "\"workspaces\" must not be empty"
    else
      [.workspaces[] |
        if (.name // null) == null or .name == "" then
          "workspace entry missing \"name\""
        elif (.path // null) == null or .path == "" then
          "workspace entry \"\(.name)\" missing \"path\""
        else
          empty
        end
      ] | if length > 0 then .[0] else empty end
    end
  ' "$file" 2>&1) || {
    echo "rcm: failed to parse $file: $errors" >&2
    return 1
  }

  if [ -n "$errors" ]; then
    echo "rcm: config error in $file: $errors" >&2
    return 1
  fi

  # Check for duplicate names
  local dup
  dup=$(jq -r '.workspaces | group_by(.name) | map(select(length > 1) | .[0].name) | .[]' "$file")
  if [ -n "$dup" ]; then
    echo "rcm: duplicate name in config: $dup" >&2
    return 1
  fi

  # Reject TAB and newline in names/paths AT THE JQ LEVEL, before any shell
  # field-splitting can swallow them. Otherwise `IFS=$'\t' read` below would
  # silently split a name like "foo<TAB>bar" into name=foo and path="bar<TAB>...",
  # bypassing validate_session_name's TAB/newline check.
  local bad_ws
  bad_ws=$(jq -r '
    [.workspaces[] |
      if (.name | test("[\\t\\n]")) then
        "workspace name must not contain TAB or newline: \(.name | @json)"
      elif (.path | test("[\\t\\n]")) then
        "workspace path must not contain TAB or newline: \(.path | @json)"
      else
        empty
      end
    ] | if length > 0 then .[0] else empty end
  ' "$file")
  if [ -n "$bad_ws" ]; then
    echo "rcm: config error in $file: $bad_ws" >&2
    return 1
  fi

  # Resolve relative workspace paths against defaults.base_path (if set).
  # Absolute paths (starting with /) are emitted unchanged.
  local base_path
  base_path=$(jq -r '.defaults.base_path // ""' "$file")
  base_path="${base_path%/}"  # strip trailing slash

  # Machine-identifier suffix appended to every emitted workspace name (used
  # to disambiguate Claude Code's Recents list when the same workspace runs
  # on multiple machines). Validated through validate_session_name so it
  # can't smuggle in regex/quote/tab/newline chars.
  local suffix
  suffix=$(jq -r '.defaults.name_suffix // ""' "$file")
  if [ -n "$suffix" ]; then
    validate_session_name "$suffix" "defaults.name_suffix" || return 1
  fi

  # Stream workspaces through validation. Any failure aborts load_config so
  # cmd_up / cmd_sync / cmd_list surface a clear error instead of silently
  # passing dangerous names downstream into pgrep / TSV state.
  local rows
  rows=$(jq -r '.workspaces[] | "\(.name)\t\(.path)"' "$file") || return 1
  local ws_name ws_path out_name
  while IFS=$'\t' read -r ws_name ws_path; do
    [ -z "$ws_name" ] && continue
    validate_session_name "$ws_name" "workspace name" || return 1
    validate_session_path "$ws_path" "workspace path" || return 1
    if [ -n "$suffix" ]; then
      out_name="${ws_name}-${suffix}"
    else
      out_name="$ws_name"
    fi
    if [ -n "$base_path" ] && [ "${ws_path:0:1}" != "/" ]; then
      printf '%s\t%s/%s\n' "$out_name" "$base_path" "$ws_path"
    else
      printf '%s\t%s\n' "$out_name" "$ws_path"
    fi
  done <<< "$rows"
}

# Print defaults.name_suffix from config, or empty string if not set.
config_name_suffix() {
  local file="$1"
  jq -r '.defaults.name_suffix // ""' "$file"
}

# Print defaults.permission_mode from config, or empty string if not set.
config_permission_mode() {
  local file="$1"
  jq -r '.defaults.permission_mode // ""' "$file"
}

# Print defaults.distro from config, or empty string if not set.
config_distro() {
  local file="$1"
  jq -r '.defaults.distro // ""' "$file"
}

# Print defaults.wsl_backend from config ("tmux" or "wt"), or empty if unset.
# Consumed by rcm_backend (lib/platform.sh) on WSL, below RCM_WSL_BACKEND and
# above the built-in default.
config_wsl_backend() {
  local file="$1"
  jq -r '.defaults.wsl_backend // ""' "$file"
}
