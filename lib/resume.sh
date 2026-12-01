# Resume-sidecar helpers. `rcm restart --resume` needs to know WHICH claude
# conversation belongs to a session name, and nothing in claude's own
# transcript records that link: the JSONL carries `sessionId` / `cwd` but no
# remote-control name (verified 2026-08-31 on claude 2.1.251), and the live
# process does not keep the transcript open, so lsof can't reveal it either.
# So rcm records the mapping itself, one file per session name — the same
# sidecar shape lib/wrappers.sh uses for the reset marker.

# Resolve the directory holding resume sidecar files.
# Order:
#   1. $RCM_RESUME_DIR (absolute)
#   2. $XDG_STATE_HOME/rcm/resume
#   3. $HOME/.local/state/rcm/resume
rcm_resume_dir() {
  if [ -n "${RCM_RESUME_DIR:-}" ]; then
    echo "$RCM_RESUME_DIR"
    return 0
  fi
  local base="${XDG_STATE_HOME:-$HOME/.local/state}"
  echo "$base/rcm/resume"
}

# Return the sidecar path for a session name. May not exist yet.
rcm_resume_file() {
  local name="$1"
  echo "$(rcm_resume_dir)/${name}.uuid"
}

# Record <uuid> as the conversation belonging to session <name>.
resume_uuid_save() {
  local name="$1" uuid="$2"
  local dir
  dir="$(rcm_resume_dir)"
  [ -d "$dir" ] || mkdir -p "$dir"
  printf '%s\n' "$uuid" > "$(rcm_resume_file "$name")"
}

# Print the recorded uuid for <name>. Returns 1 when no sidecar exists or
# it is empty, so callers can distinguish "never recorded" from a value.
resume_uuid_load() {
  local name="$1" file
  file="$(rcm_resume_file "$name")"
  [ -s "$file" ] || return 1
  local uuid
  uuid="$(head -1 "$file" | tr -d '[:space:]')"
  [ -n "$uuid" ] || return 1
  printf '%s\n' "$uuid"
}

# Directory where claude keeps the transcripts for workspace <path>.
# Uses claude_project_slug (lib/launcher-tmux.sh), which already mirrors
# claude's own slug convention. RCM_CLAUDE_PROJECTS overrides the root so
# tests can redirect it.
resume_transcript_dir() {
  local path="$1"
  local root="${RCM_CLAUDE_PROJECTS:-${HOME}/.claude/projects}"
  echo "${root}/$(claude_project_slug "$path")"
}

# Print the uuid of the most recently modified transcript for workspace
# <path> (the JSONL basename minus the extension). Returns 1 when the
# project dir is absent or holds no transcript.
#
# This is the BOOTSTRAP path only — used the first time a session is
# resumed, before a sidecar exists. It is ambiguous when two rcm sessions
# share one workspace path (`rcm fork`), which is why cmd_restart refuses
# to bootstrap in that case instead of guessing.
resume_newest_uuid() {
  local path="$1" dir newest base
  dir="$(resume_transcript_dir "$path")"
  [ -d "$dir" ] || return 1
  # `|| true`: with `set -o pipefail` a non-matching glob makes ls fail, and a
  # bare assignment adopts that status — which would abort an errexit caller
  # instead of returning 1 here. (It survives today only because every caller
  # wraps this in a command substitution and bash's inherit_errexit is off.)
  newest="$(ls -1t "$dir"/*.jsonl 2>/dev/null | head -1)" || true
  [ -n "$newest" ] || return 1
  base="$(basename "$newest")"
  printf '%s\n' "${base%.jsonl}"
}

# Print the stop_reason of the last message-bearing record in <jsonl>.
resume_last_stop_reason() {
  local file="$1"
  # `|| true` for the same reason as resume_newest_uuid: a truncated trailing
  # line — exactly what a SIGKILL'd claude leaves behind, the case --resume
  # exists for — makes jq exit non-zero after emitting the good records, and
  # pipefail would turn that into an abort of the caller. Take what jq read.
  local last
  last="$(jq -r 'select(.message != null) | .message.stop_reason // "none"' \
            "$file" 2>/dev/null | tail -1)" || true
  printf '%s\n' "${last:-none}"
}

# Type `/resume <uuid>` into session <name>'s tmux window, then submit it.
# The text and the Enter go in two separate send-keys calls on purpose:
# claude's TUI opens a slash-command autocomplete while the line is being
# typed, and submitting in the same call can select a menu entry instead of
# the typed text. Verified against claude 2.1.251 on 2026-08-31.
resume_send() {
  local name="$1" uuid="$2" session
  session="$(rcm_tmux_session)"
  rcm_tmux send-keys -t "$(rcm_tmux_window "$name" "$session")" "/resume ${uuid}" || return 1
  rcm_tmux send-keys -t "$(rcm_tmux_window "$name" "$session")" Enter || return 1
}
