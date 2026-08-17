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
# Usage: state_append <name> <path>
# Writes one TSV row: name<TAB>path<TAB>launched_at (ISO-8601 UTC).
# Constraint: name and path must not contain tab or newline characters.
state_append() {
  local name="$1" path="$2"
  state_ensure_dir
  local ts
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  printf '%s\t%s\t%s\n' "$name" "$path" "$ts" >> "$(state_file_path)"
}

# Append a batch of entries from stdin (TSV: name<TAB>path).
# Same timestamp is applied to all rows in the batch.
state_append_batch() {
  state_ensure_dir
  local ts file name path
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  file="$(state_file_path)"
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    printf '%s\t%s\t%s\n' "$name" "$path" "$ts" >> "$file"
  done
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
