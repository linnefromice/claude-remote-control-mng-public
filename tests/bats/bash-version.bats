#!/usr/bin/env bats

load '../helpers/setup.bash'

# These run only where /bin/bash is 3.x (macOS); elsewhere the guard is a no-op.
old_bash_or_skip() {
  [ -x /bin/bash ] || skip "no /bin/bash"
  /bin/bash -c '[ "${BASH_VERSINFO[0]}" -lt 4 ]' || skip "/bin/bash is already 4+"
}

@test "rcm started by bash 3 re-execs under a bash 4+ candidate" {
  old_bash_or_skip
  modern=""
  for b in $(type -ap bash) /opt/homebrew/bin/bash /usr/local/bin/bash; do
    if [ -x "$b" ] && "$b" -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]' 2>/dev/null; then modern="$b"; break; fi
  done
  [ -n "$modern" ] || skip "no bash 4+ installed"
  RCM_BASH_CANDIDATES="$modern" run /bin/bash "$RCM_ROOT/bin/rcm" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"usage: rcm"* ]]
}

@test "rcm started by bash 3 with no bash 4+ fails with a clear message" {
  old_bash_or_skip
  RCM_BASH= RCM_BASH_CANDIDATES=/nonexistent/bash run /bin/bash "$RCM_ROOT/bin/rcm" --help
  [ "$status" -eq 1 ]
  [[ "$output" == *"bash 4+ is required"* ]]
}

@test "RCM_BASH pointing at bash 3 is not accepted as a re-exec target" {
  old_bash_or_skip
  RCM_BASH=/bin/bash RCM_BASH_CANDIDATES=/nonexistent/bash run /bin/bash "$RCM_ROOT/bin/rcm" --help
  [ "$status" -eq 1 ]
  [[ "$output" == *"bash 4+ is required"* ]]
}
