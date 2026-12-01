# Session state file helpers.
# Tracks workspaces launched by `rcm up` / `rcm spot` so that `rcm down` can
# find and terminate the corresponding `claude --remote-control` processes.
# Requires bash 4+.

# Resolve the state file path.
# Order:
#   1. $RCM_STATE_FILE (absolute)
#   2. $XDG_STATE_HOME/rcm/session.tsv
#   3. $HOME/.local/state/rcm/session.tsv
state_file_path() {
  if [ -n "${RCM_STATE_FILE:-}" ]; then
    echo "$RCM_STATE_FILE"
    return 0
  fi
  local base="${XDG_STATE_HOME:-$HOME/.local/state}"
  echo "$base/rcm/session.tsv"
}

# Ensure parent directory of the state file exists.
state_ensure_dir() {
  local file dir
  file="$(state_file_path)"
  dir="$(dirname "$file")"
  [ -d "$dir" ] || mkdir -p "$dir"
}

# Truncate the state file (creating parent dir if needed).
state_clear() {
  state_ensure_dir
  : > "$(state_file_path)"
}

# Append a single entry to the state file.
# Usage: state_append <name> <path> [<group>]
# Writes one TSV row: name<TAB>path<TAB>launched_at (ISO-8601 UTC), plus
# <TAB>group when a group is given (`--group` on up/spot/fork, so a batch
# launched for one task can be stopped together with `rcm down --group`).
# Constraint: name, path and group must not contain tab or newline characters.
state_append() {
  local name="$1" path="$2" group="${3:-}"
  state_ensure_dir
  local ts
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  _state_row "$name" "$path" "$ts" "$group" >> "$(state_file_path)"
}

# Format one state row (no trailing-newline surprises): see state_append.
_state_row() {
  local name="$1" path="$2" ts="$3" group="${4:-}"
  if [ -n "$group" ]; then
    printf '%s\t%s\t%s\t%s\n' "$name" "$path" "$ts" "$group"
  else
    printf '%s\t%s\t%s\n' "$name" "$path" "$ts"
  fi
}

# Append a batch of entries from stdin (TSV: name<TAB>path).
# Same timestamp (and optional <group>) is applied to all rows in the batch.
# Usage: ... | state_append_batch [<group>]
state_append_batch() {
  state_ensure_dir
  local group="${1:-}" ts file name path
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  file="$(state_file_path)"
  while IFS=$'\t' read -r name path _ || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    _state_row "$name" "$path" "$ts" "$group" >> "$file"
  done
}

# Print the group recorded for <name> (empty when none).
state_group_of() {
  state_read | awk -F'\t' -v t="$1" '$1 == t { g = $4 } END { print g }'
}

# Print the names whose group is <group>, one per line.
state_names_in_group() {
  state_read | awk -F'\t' -v g="$1" '$1 != "" && $4 == g { print $1 }'
}

# Print state file contents to stdout. Empty if no file or empty file.
state_read() {
  local file
  file="$(state_file_path)"
  [ -f "$file" ] || return 0
  cat "$file"
}

# Print the names currently in the state file, one per line.
state_names() {
  state_read | awk -F'\t' 'NF >= 1 && $1 != "" { print $1 }'
}

# Return 0 if <name> is present in the state file, 1 otherwise.
state_has_name() {
  local target="$1"
  local file
  file="$(state_file_path)"
  [ -f "$file" ] || return 1
  awk -F'\t' -v t="$target" '$1 == t { found=1; exit } END { exit !found }' "$file"
}

# Remove all rows whose name column matches <name>. No-op if file missing.
# Atomic-ish: write filtered rows to a temp file then mv.
state_remove() {
  local target="$1"
  local file tmp
  file="$(state_file_path)"
  [ -f "$file" ] || return 0
  tmp="${file}.tmp.$$"
  awk -F'\t' -v t="$target" '$1 != t' "$file" > "$tmp"
  mv "$tmp" "$file"
}
