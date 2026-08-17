# Load a dotenv-style file.
# Requires bash 4+ (uses ${!key} indirection and ${var:offset:length}).
# Rules:
#   - KEY=VALUE lines (optionally prefixed with `export `)
#   - lines starting with # are ignored
#   - blank lines are ignored
#   - matching surrounding single or double quotes on VALUE are stripped;
#     unbalanced quotes are kept literally
#   - any already-set environment variable is preserved (even when empty)
#   - missing file is a no-op
#   - RCM_SKIP_DOTENV=1 disables loading entirely

dotenv_load() {
  local file="$1"
  if [ "${RCM_SKIP_DOTENV:-}" = "1" ]; then
    return 0
  fi
  if [ ! -f "$file" ]; then
    return 0
  fi

  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    # Strip leading whitespace
    line="${line#"${line%%[![:space:]]*}"}"
    # Skip blank and comment lines
    [ -z "$line" ] && continue
    [ "${line:0:1}" = "#" ] && continue
    # Strip optional `export ` prefix
    if [ "${line:0:7}" = "export " ]; then
      line="${line:7}"
    fi
    # Must contain =
    case "$line" in
      *=*) ;;
      *) continue ;;
    esac
    key="${line%%=*}"
    value="${line#*=}"
    # Strip matching surrounding quotes
    case "$value" in
      \"*\") value="${value#\"}"; value="${value%\"}" ;;
      \'*\') value="${value#\'}"; value="${value%\'}" ;;
    esac
    # Skip if key is already set (even when empty)
    if [ "${!key+set}" = "set" ]; then
      continue
    fi
    export "$key=$value"
  done < "$file"
}
