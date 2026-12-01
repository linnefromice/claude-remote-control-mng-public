# Common bats setup. Load this at the top level of each .bats file (not inside setup()).
# Usage: load '../helpers/setup.bash'

# RCM_ROOT = repository root (resolved relative to this file)
RCM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export RCM_ROOT

# Add bin/ to PATH so tests can invoke `rcm` directly
PATH="$RCM_ROOT/bin:$PATH"
export PATH

# Library directory (for direct sourcing in unit tests)
RCM_LIB="$RCM_ROOT/lib"
export RCM_LIB

# Disable .env loading during tests unless a test opts in
export RCM_SKIP_DOTENV=1

