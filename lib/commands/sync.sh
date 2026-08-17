# `rcm sync` — git-sync every configured workspace.
# Depends on: lib/config.sh (resolve_config_path, config_normalize_to_json,
#             load_config), lib/sync.sh (sync_all).
cmd_sync() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        echo "usage: rcm sync"
        return 0 ;;
      *)
        echo "rcm sync: unknown argument: $1" >&2
        return 1 ;;
    esac
  done
  local config_path tsv
  config_path="$(resolve_config_path)"
  config_path="$(config_normalize_to_json "$config_path")"
  tsv="$(load_config "$config_path")"
  echo "$tsv" | sync_all
}
