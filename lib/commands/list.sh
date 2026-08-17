# `rcm list` — print configured workspaces and their on-disk status.
# Depends on: lib/config.sh (resolve_config_path, config_normalize_to_json,
#             load_config).
cmd_list() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        echo "usage: rcm list"
        return 0 ;;
      *)
        echo "rcm list: unknown argument: $1" >&2
        return 1 ;;
    esac
  done
  local config_path tsv
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  tsv="$(load_config "$config_path")"
  local name path status
  while IFS=$'\t' read -r name path; do
    [ -z "$name" ] && continue
    if [ ! -d "$path" ]; then
      status="(missing)"
    elif [ ! -d "$path/.git" ]; then
      status="(not a git repo)"
    else
      status="ok"
    fi
    printf '%-12s %-8s %s\n' "$name" "$status" "$path"
  done <<< "$tsv"
}
