# `rcm view` — open a running mac session as a new Ghostty tab, attached
# directly to its tmux window. Complements `rcm reset`: reset relaunches
# claude inside a window, view just gets a human into that window fast
# (WSL doesn't need this — each session already has its own Windows
# Terminal tab).
#
# With --all, opens one tab per CONFIGURED session that is currently
# running, i.e. the intersection of `load_config`'s names and the tmux
# session's windows. Ad-hoc `rcm spot` / `rcm fork` windows are therefore
# left alone — use `rcm view <name>` for those.
#
# Depends on: lib/platform.sh (require_platform_any), lib/config.sh
#             (validate_session_name, resolve_config_path,
#             config_normalize_to_json, load_config),
#             lib/launcher-tmux.sh (rcm_tmux, rcm_tmux_session),
#             lib/viewer-mac.sh (ghostty_view_window).

# Names of the tmux windows in <session>, one per line. Fails (non-zero)
# when the session doesn't exist, so callers can tell "no such session"
# apart from "session with no matching windows".
_rcm_view_windows() {
  local session="$1"
  rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null
}

cmd_view() {
  require_platform_any mac || return 1

  local name="" all=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'USAGE'
usage: rcm view [--dry-run] <name>
       rcm view [--dry-run] --all
  Open a new Ghostty tab (or window, if none exist) attached directly to
  the tmux window for session <name>, inside the shared rcm tmux session.
  <name> must match a session currently visible in `rcm status` / `tmux
  list-windows -t rcm` — the canonical post-suffix name, same convention
  as `rcm down --name` and `rcm reset <name>`.

  --all       Open a tab for every session in the active config that is
              currently running, in config order. Configured sessions
              that aren't running are reported and skipped; running
              sessions that aren't in the config (`rcm spot` / `rcm fork`
              ad-hoc windows) are left alone. Cannot be combined with
              <name>.
  --dry-run   Print the osascript command(s) without opening Ghostty
              (equivalent to RCM_DRY_RUN=1).
USAGE
        return 0 ;;
      --all) all=1; shift ;;
      --dry-run) RCM_DRY_RUN=1; shift ;;
      -*)
        echo "rcm view: unknown flag: $1" >&2
        return 1 ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          echo "rcm view: unexpected extra argument: $1" >&2
          return 1
        fi
        shift ;;
    esac
  done

  if [ "$all" -eq 1 ] && [ -n "$name" ]; then
    echo "rcm view: --all cannot be combined with a <name>" >&2
    return 1
  fi

  local session
  session="$(rcm_tmux_session)"

  if [ "$all" -eq 0 ]; then
    if [ -z "$name" ]; then
      echo "rcm view: <name> is required" >&2
      echo "usage: rcm view [--dry-run] <name>" >&2
      echo "       rcm view [--dry-run] --all" >&2
      return 1
    fi

    validate_session_name "$name" "rcm view: name" || return 1

    if ! _rcm_view_windows "$session" | grep -qxF "$name"; then
      echo "rcm view: no running tmux window '$name' in tmux session '$session' (check \`rcm status\`)" >&2
      return 1
    fi

    ghostty_view_window "$session" "$name"
    return
  fi

  # --all: intersect the config's names with the live tmux windows.
  # `list-windows` is run ONCE — polling it per config entry would be a
  # tmux round-trip per workspace for no benefit.
  local windows
  if ! windows="$(_rcm_view_windows "$session")" || [ -z "$windows" ]; then
    echo "rcm view: tmux session '$session' has no windows (nothing launched? check \`rcm status\`)" >&2
    return 1
  fi

  local config_path tsv
  config_path="$(resolve_config_path)" || return 1
  config_path="$(config_normalize_to_json "$config_path")" || return 1
  tsv="$(load_config "$config_path")" || return 1

  # Walk the config in order so the tabs open in the order the user reads
  # in `rcm list`, rather than tmux's window order.
  local targets=() missing=() cfg_name _cfg_path
  while IFS=$'\t' read -r cfg_name _cfg_path || [ -n "$cfg_name" ]; do
    [ -z "$cfg_name" ] && continue
    # Defense-in-depth: load_config already validates, but the name is
    # about to be embedded in an AppleScript string literal.
    validate_session_name "$cfg_name" "rcm view: config name" || return 1
    if printf '%s\n' "$windows" | grep -qxF "$cfg_name"; then
      targets+=("$cfg_name")
    else
      missing+=("$cfg_name")
    fi
  done <<< "$tsv"

  if [ "${#missing[@]}" -gt 0 ]; then
    printf '[view] skipped (not running): %s\n' "${missing[*]}"
  fi

  if [ "${#targets[@]}" -eq 0 ]; then
    echo "[view] no configured session is running in tmux session '$session' (nothing to open)"
    return 0
  fi

  # Open every target even if one fails, so a single AppleScript error
  # doesn't strand the remaining tabs; report the failures at the end.
  local n failed=()
  for n in "${targets[@]}"; do
    printf '[view] %s\n' "$n"
    if ! ghostty_view_window "$session" "$n"; then
      failed+=("$n")
    fi
  done

  if [ "${#failed[@]}" -gt 0 ]; then
    echo "rcm view: failed to open ${#failed[@]} of ${#targets[@]} tab(s): ${failed[*]}" >&2
    return 1
  fi
  printf '[view] opened %d tab(s)\n' "${#targets[@]}"
}
