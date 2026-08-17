#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  "$RCM_ROOT/tests/fixtures/make-fixtures.sh" "$TMP" >/dev/null
}

teardown() {
  rm -rf "$TMP"
}

@test "sync_one returns ok on clean repo and advances to remote head" {
  source "$RCM_LIB/sync.sh"
  result=$(sync_one "$TMP/clean")
  [[ "$result" == ok* ]]
  # Should be at the latest commit (v2 contents)
  [ "$(cat "$TMP/clean/file.txt")" = "v2" ]
}

@test "sync_one returns ok and prints branch name in the message" {
  source "$RCM_LIB/sync.sh"
  result=$(sync_one "$TMP/clean")
  [[ "$result" == *"on main"* ]]
}

@test "sync_one returns warn:checkout when working copy is dirty on a feature branch" {
  source "$RCM_LIB/sync.sh"
  # Modern git allows switching branches even with a dirty working copy when
  # the change can be carried across (no conflict between the file's content
  # in the source and target branches). To genuinely block the checkout, we
  # commit a divergent content on the feature branch first, then dirty the
  # SAME file with yet another value. Now switching back to `main` would
  # need to overwrite both the committed difference AND the uncommitted
  # change → git refuses with a checkout error.
  (
    cd "$TMP/dirty"
    git config user.email "test@example.com"
    git config user.name "Test"
    git checkout -q -b feature-y
    echo "feature-version" > file.txt
    git commit -qam "feature commit"
    echo "uncommitted-on-feature" > file.txt
  )
  result=$(sync_one "$TMP/dirty")
  [[ "$result" == warn:checkout* ]]
}

@test "sync_one returns ok when on feature branch and switches back to default" {
  source "$RCM_LIB/sync.sh"
  result=$(sync_one "$TMP/feature")
  [[ "$result" == ok* ]]
  branch=$(git -C "$TMP/feature" rev-parse --abbrev-ref HEAD)
  [ "$branch" = "main" ]
}

@test "sync_one returns ok when origin/HEAD missing (set-head fallback)" {
  source "$RCM_LIB/sync.sh"
  result=$(sync_one "$TMP/no-origin-head")
  [[ "$result" == ok* ]]
}

@test "sync_one returns skip when path does not exist" {
  source "$RCM_LIB/sync.sh"
  result=$(sync_one "$TMP/does-not-exist")
  [[ "$result" == skip* ]]
  [[ "$result" == *"path not found"* ]]
}

@test "sync_one returns skip when path is not a git repo" {
  source "$RCM_LIB/sync.sh"
  mkdir -p "$TMP/notgit"
  result=$(sync_one "$TMP/notgit")
  [[ "$result" == skip* ]]
  [[ "$result" == *"not a git repo"* ]]
}

@test "sync_all runs sync_one for each workspace and prints log_sync lines" {
  source "$RCM_LIB/log.sh"
  source "$RCM_LIB/sync.sh"
  # Provide TSV input via process substitution
  output=$(printf 'a\t%s\nb\t%s\n' "$TMP/clean" "$TMP/feature" | sync_all)
  [[ "$output" == *"[sync] a"*"✓"*"on main"* ]]
  [[ "$output" == *"[sync] b"*"✓"*"on main"* ]]
}

@test "sync_all prints skip lines for missing paths" {
  source "$RCM_LIB/log.sh"
  source "$RCM_LIB/sync.sh"
  output=$(printf 'gone\t/nope\n' | sync_all)
  [[ "$output" == *"[sync] gone"*"×"*"path not found"* ]]
}
