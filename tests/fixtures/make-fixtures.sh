#!/usr/bin/env bash
# Create local bare repos + working copies for sync tests.
# Usage: tests/fixtures/make-fixtures.sh <output_dir>
# Result layout under <output_dir>:
#   remote.git/                    bare remote with default branch "main", initial commit, plus an extra commit on main
#   clean/                         working copy on main, one commit behind remote
#   dirty/                         working copy on main with uncommitted change
#   feature/                       working copy on feature branch (one commit ahead of remote main)
#   no-origin-head/                working copy where refs/remotes/origin/HEAD is missing (set-head fallback test)
set -euo pipefail

out="${1:?usage: make-fixtures.sh <output_dir>}"
rm -rf "$out"
mkdir -p "$out"
cd "$out"

# Bare remote
git init --bare -b main remote.git >/dev/null

# Seed working copy used to push two commits to the bare remote
git clone remote.git _seed >/dev/null 2>&1
(
  cd _seed
  git config user.email "test@example.com"
  git config user.name "Test"
  git checkout -q -b main
  echo "v1" > file.txt
  git add file.txt
  git commit -q -m "v1"
  git push -q origin main
  echo "v2" > file.txt
  git commit -qam "v2"
  git push -q origin main
)
rm -rf _seed

# clean: working copy one commit behind remote
git clone -b main remote.git clean >/dev/null 2>&1
(
  cd clean
  git config user.email "test@example.com"
  git config user.name "Test"
  git reset -q --hard HEAD~1
)

# dirty: working copy on main with uncommitted modification
git clone -b main remote.git dirty >/dev/null 2>&1
(
  cd dirty
  git config user.email "test@example.com"
  git config user.name "Test"
  echo "uncommitted" > file.txt
)

# feature: working copy on a feature branch with a local commit
git clone -b main remote.git feature >/dev/null 2>&1
(
  cd feature
  git config user.email "test@example.com"
  git config user.name "Test"
  git checkout -q -b feature-x
  echo "feature" > feature.txt
  git add feature.txt
  git commit -q -m "feature commit"
)

# no-origin-head: working copy where origin/HEAD symbolic-ref is removed
git clone -b main remote.git no-origin-head >/dev/null 2>&1
(
  cd no-origin-head
  git config user.email "test@example.com"
  git config user.name "Test"
  git symbolic-ref -d refs/remotes/origin/HEAD
)
