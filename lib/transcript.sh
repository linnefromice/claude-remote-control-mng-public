# Read a tracked session's claude transcript (the JSONL claude writes under
# ~/.claude/projects/<slug>/). Used by `rcm status --activity` (and so
# `rcm board`) to learn what a session said and whether it is mid-turn,
# without scraping the tmux pane — pane text can't tell claude's greyed-out
# prompt suggestion from real input, and the footer that says
# "esc to interrupt" gets truncated on narrow windows.
# Depends on: lib/state.sh, lib/resume.sh (resume_uuid_load,
#             resume_newest_uuid, resume_transcript_dir).

# Print the transcript path for tracked session <name>.
#
# The newest transcript in the workspace's project dir is the live one:
# claude appends to it on every turn, and a `reset` without `/resume` starts
# a new file that then becomes the newest. That breaks down when two tracked
# sessions share the workspace path (`rcm fork`); there the resume sidecar
# is the only link from a name to a conversation, so require it rather than
# guess. Returns 1 with a message on stderr when no transcript can be
# resolved.
transcript_for_session() {
  local name="$1" path sharing uuid dir
  path="$(state_read | awk -F'\t' -v n="$name" '$1 == n { p = $2 } END { print p }')"
  if [ -z "$path" ]; then
    echo "rcm: '$name' is not a tracked session (see rcm status)" >&2
    return 1
  fi
  dir="$(resume_transcript_dir "$path")"
  sharing="$(state_read | awk -F'\t' -v p="$path" '$2 == p' | wc -l | tr -d ' ')"
  if [ "$sharing" -gt 1 ]; then
    if ! uuid="$(resume_uuid_load "$name")"; then
      echo "rcm: $sharing sessions share $path, so the newest transcript could belong to any of them;" >&2
      echo "     write the conversation id to $(rcm_resume_file "$name") to pick one" >&2
      return 1
    fi
  elif ! uuid="$(resume_newest_uuid "$path")"; then
    echo "rcm: no transcript yet for '$name' under $dir" >&2
    return 1
  fi
  if [ ! -f "$dir/$uuid.jsonl" ]; then
    echo "rcm: transcript $dir/$uuid.jsonl does not exist" >&2
    return 1
  fi
  printf '%s\n' "$dir/$uuid.jsonl"
}

# Print the text of the last assistant record in <jsonl> that carries text
# (tool-only records are skipped). A turn usually ends with one such record,
# so this is the reply the user would read. Prints nothing if there is none.
# `jq -R 'fromjson?'` skips a truncated trailing line instead of failing.
transcript_last_text() {
  local file="$1"
  jq -Rrn '
    [ inputs | fromjson? | select(.type == "assistant")
      | [ .message.content[]? | select(.type == "text") | .text ]
      | select(length > 0) | join("\n") ] | last // empty
  ' "$file" 2>/dev/null || true
}

# Print what the conversation in <jsonl> is doing, judged from its last
# user/assistant record (claude also appends system / attachment / mode
# records, which say nothing about the turn):
#   new      no user or assistant record yet
#   idle     the turn finished (end_turn or another terminal stop_reason),
#            or the user interrupted it
#   asking   the turn is parked on an AskUserQuestion menu
#   working  a tool call or a model response is in flight
# `reduce` keeps only the last match, so a large transcript isn't loaded
# whole. A turn that ends while background agents run reads `idle`: the
# turn is over, and claude starts a new one when they report back.
transcript_activity() {
  local file="$1"
  jq -Rrn '
    reduce (inputs | fromjson? | select(.type == "user" or .type == "assistant")) as $x
      (null; $x)
    | if . == null then "new"
      elif .type == "assistant" then
        if any(.message.content[]?; type == "object" and .type == "tool_use" and .name == "AskUserQuestion")
          then "asking"
        elif .message.stop_reason == null or .message.stop_reason == "tool_use"
          then "working"
        else "idle" end
      else
        [ .message.content
          | if type == "string" then . else (.[]? | select(.type == "text") | .text) end ]
        | if any(.[]; startswith("[Request interrupted")) then "idle" else "working" end
      end
  ' "$file" 2>/dev/null || echo "unknown"
}

# Seconds since <file> was last modified (GNU and BSD stat differ).
transcript_age_seconds() {
  local file="$1" mtime
  mtime="$(stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null)" || return 1
  echo $(( $(date +%s) - mtime ))
}

# Activity of tracked session <name>: `dead` when its claude is not running
# (a transcript cut off mid-turn would otherwise read `working` forever),
# else transcript_activity of its transcript, or `unknown` if none resolves.
# Needs _rcm_down_pgrep (lib/commands/down.sh).
session_activity() {
  local name="$1" file
  if ! _rcm_down_pgrep "$name" >/dev/null 2>&1; then
    echo "dead"; return 0
  fi
  if ! file="$(transcript_for_session "$name" 2>/dev/null)"; then
    echo "unknown"; return 0
  fi
  transcript_activity "$file"
}
