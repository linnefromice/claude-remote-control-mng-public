# Git sync helpers.
# Requires bash 4+ and git.

# Sync a single repository.
# Prints one of:
#   ok:<short_sha> on <branch>
#   warn:checkout:<msg>
#   warn:fetch:<msg>
#   warn:pull:<msg>
#   warn:default-branch:<msg>
#   skip:<msg>
sync_one() {
  local path="$1"

  if [ ! -d "$path" ]; then
    echo "skip:path not found ($path)"
    return 0
  fi
  if [ ! -d "$path/.git" ]; then
    echo "skip:not a git repo ($path)"
    return 0
  fi

  # Detect default branch via origin/HEAD; fall back to remote set-head --auto
  local default_branch
  default_branch=$(git -C "$path" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@' || true)
  if [ -z "$default_branch" ]; then
    if ! git -C "$path" remote set-head origin --auto >/dev/null 2>&1; then
      echo "warn:default-branch:cannot determine default branch"
      return 0
    fi
    default_branch=$(git -C "$path" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@' || true)
    if [ -z "$default_branch" ]; then
      echo "warn:default-branch:cannot determine default branch"
      return 0
    fi
  fi

  local err
  if ! err=$(git -C "$path" checkout -q "$default_branch" 2>&1); then
    echo "warn:checkout:${err:-checkout '$default_branch' failed}"
    return 0
  fi
  if ! err=$(git -C "$path" fetch -q 2>&1); then
    echo "warn:fetch:${err:-fetch failed}"
    return 0
  fi
  if ! err=$(git -C "$path" pull -q 2>&1); then
    echo "warn:pull:${err:-pull failed}"
    return 0
  fi

  local sha
  sha=$(git -C "$path" rev-parse --short HEAD)
  echo "ok:updated to $sha on $default_branch"
}

# Run sync_one for each workspace read from stdin (TSV: name<TAB>path).
# Prints one [sync] line per workspace via log_sync.
# Depends on log.sh being sourced.
sync_all() {
  local name path raw status msg
  while IFS=$'\t' read -r name path || [ -n "$name" ]; do
    [ -z "$name" ] && continue
    raw=$(sync_one "$path")
    status="${raw%%:*}"
    msg="${raw#*:}"
    case "$status" in
      ok|skip)
        log_sync "$name" "$status" "$msg"
        ;;
      warn)
        # raw is warn:<subtype>:<msg> — collapse subtype into status
        local rest="${raw#warn:}"
        local subtype="${rest%%:*}"
        local actual_msg="${rest#*:}"
        log_sync "$name" "warn:$subtype" "$actual_msg"
        ;;
      *)
        log_sync "$name" "$status" "$msg"
        ;;
    esac
  done
}
