#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  # Allow .env loading for these tests
  unset RCM_SKIP_DOTENV
  TMP="$(mktemp -d)"
  cd "$TMP"
}

teardown() {
  rm -rf "$TMP"
  unset FOO BAR BAZ QUX EXPORTED
}

@test "loads simple KEY=VALUE lines" {
  cat > .env <<'EOF'
FOO=hello
BAR=world
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ "$FOO" = "hello" ]
  [ "$BAR" = "world" ]
}

@test "ignores blank lines and comments" {
  cat > .env <<'EOF'
# leading comment

FOO=hello
# trailing comment
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ "$FOO" = "hello" ]
}

@test "strips surrounding double and single quotes" {
  cat > .env <<'EOF'
FOO="quoted-double"
BAR='quoted-single'
BAZ=unquoted
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ "$FOO" = "quoted-double" ]
  [ "$BAR" = "quoted-single" ]
  [ "$BAZ" = "unquoted" ]
}

@test "accepts 'export KEY=VALUE' prefix" {
  cat > .env <<'EOF'
export EXPORTED=yes
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ "$EXPORTED" = "yes" ]
}

@test "does not override existing environment" {
  export FOO=preset
  cat > .env <<'EOF'
FOO=fromfile
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ "$FOO" = "preset" ]
}

@test "preserves existing variable even when its value is empty" {
  export FOO=""
  cat > .env <<'EOF'
FOO=fromfile
EOF
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ -z "${FOO}" ]
  # Confirm FOO is set (not unset) by checking that ${FOO+set} == set
  [ "${FOO+set}" = "set" ]
}

@test "silently skips when file does not exist" {
  source "$RCM_LIB/dotenv.sh"
  run dotenv_load .env
  [ "$status" -eq 0 ]
}

@test "RCM_SKIP_DOTENV=1 makes dotenv_load a no-op" {
  cat > .env <<'EOF'
FOO=loaded
EOF
  export RCM_SKIP_DOTENV=1
  source "$RCM_LIB/dotenv.sh"
  dotenv_load .env
  [ -z "${FOO:-}" ]
}
