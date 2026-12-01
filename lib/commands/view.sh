# `rcm view` — open a running session as a new terminal tab attached directly
# to its tmux window: a Ghostty tab on mac, a Windows Terminal tab on the WSL
# tmux backend. Complements `rcm reset`: reset relaunches claude inside a
# window, view just gets a human into that window fast. Requires the tmux
# backend — under the wt backend each session already owns its own WT tab, so
# there is nothing to open.
#
# With --all, opens one tab per CONFIGURED session that is currently
# running, i.e. the intersection of `load_config`'s names and the tmux
# session's windows. Ad-hoc `rcm spot` / `rcm fork` windows are therefore
# left alone — use `rcm view <name>` for those.
#
# Depends on: lib/platform.sh (require_tmux_backend, detect_platform),
#             lib/config.sh (validate_session_name, resolve_config_path,
#             config_normalize_to_json, load_config, config_distro),
#             lib/launcher-tmux.sh (rcm_tmux, rcm_tmux_session),
#             lib/viewer-mac.sh (ghostty_view_window),
#             lib/viewer-wsl.sh (wsl_view_window).

# Names of the tmux windows in <session>, one per line. Fails (non-zero)
# when the session doesn't exist, so callers can tell "no such session"
# apart from "session with no matching windows".
_rcm_view_windows() {
  local session="$1"
  rcm_tmux list-windows -t "$session" -F '#W' 2>/dev/null
}

# Open one viewer tab for tmux window <name>, dispatching by platform: Ghostty
# on mac, Windows Terminal on WSL. <distro> is only used on WSL (ignored on mac).
_rcm_view_open() {
  local session="$1" name="$2" distro="$3"
  if [ "$(detect_platform)" = "wsl" ]; then
    wsl_view_window "$distro" "$session" "$name"
  else
    ghostty_view_window "$session" "$name"
  fi
}

cmd_view() {
  local name="" all=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        cat <<'USAGE'
usage: rcm view [--dry-run] <name>
       rcm view [--dry-run] --all
  Open a new terminal tab attached directly to the tmux window for session
  <name>, inside the shared rcm tmux session: a Ghostty tab on mac, a
  Windows Terminal tab on the WSL tmux backend. Requires the tmux backend
  (under the wt backend each session already has its own WT tab).
  <name> must match a session currently visible in `rcm status` / `tmux
  list-windows -t rcm` — the canonical post-suffix name, same convention
  as `rcm down --name` and `rcm reset <name>`.

  --all       Open a tab for every session in the active config that is
              currently running, in config order. Configured sessions
              that aren't running are reported and skipped; running
              sessions that aren't in the config (`rcm spot` / `rcm fork`
              ad-hoc windows) are left alone. Cannot be combined with
              <name>.
  --dry-run   Print the underlying command(s) without opening a tab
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

  require_tmux_backend || return 1

  local session
  session="$(rcm_tmux_session)"

  # On WSL the viewer tab needs the distro (for `wsl.exe -d <distro>`); mac's
  # Ghostty viewer ignores it. Resolve once here so both the single and --all
  # paths share it.
  local view_distro=""
  if [ "$(detect_platform)" = "wsl" ]; then
    local vcfg
    vcfg="$(resolve_config_path)" || return 1
    vcfg="$(config_normalize_to_json "$vcfg")" || return 1
    view_distro="$(config_distro "$vcfg")"
  fi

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

    _rcm_view_open "$session" "$name" "$view_distro"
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
    if ! _rcm_view_open "$session" "$n" "$view_distro"; then
      failed+=("$n")
    fi
  done

  if [ "${#failed[@]}" -gt 0 ]; then
    echo "rcm view: failed to open ${#failed[@]} of ${#targets[@]} tab(s): ${failed[*]}" >&2
    return 1
  fi
  printf '[view] opened %d tab(s)\n' "${#targets[@]}"
}
