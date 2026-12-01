#!/usr/bin/env bats

load '../helpers/setup.bash'

setup() {
  TMP="$(mktemp -d)"
  cd "$TMP"
}

teardown() {
  rm -rf "$TMP"
  unset RCM_CONFIG XDG_CONFIG_HOME HOME_OVERRIDE
}

@test "resolve_config_path returns RCM_CONFIG when it's an absolute path that exists" {
  source "$RCM_LIB/config.sh"
  touch "$TMP/workspaces.json"
  export RCM_CONFIG="$TMP/workspaces.json"
  result=$(resolve_config_path)
  [ "$result" = "$TMP/workspaces.json" ]
}

@test "resolve_config_path resolves relative RCM_CONFIG against RCM_ROOT" {
  source "$RCM_LIB/config.sh"
  mkdir -p "$RCM_ROOT/config"
  touch "$RCM_ROOT/config/.testfile.json"
  export RCM_CONFIG="config/.testfile.json"
  result=$(resolve_config_path)
  [ "$result" = "$RCM_ROOT/config/.testfile.json" ]
  rm "$RCM_ROOT/config/.testfile.json"
}

@test "resolve_config_path falls back to XDG_CONFIG_HOME/rcm/workspaces.json" {
  source "$RCM_LIB/config.sh"
  mkdir -p "$TMP/xdg/rcm"
  touch "$TMP/xdg/rcm/workspaces.json"
  unset RCM_CONFIG
  export XDG_CONFIG_HOME="$TMP/xdg"
  result=$(resolve_config_path)
  [ "$result" = "$TMP/xdg/rcm/workspaces.json" ]
}

@test "resolve_config_path falls back to ~/.config/rcm/workspaces.json when XDG not set" {
  source "$RCM_LIB/config.sh"
  mkdir -p "$TMP/home/.config/rcm"
  touch "$TMP/home/.config/rcm/workspaces.json"
  unset RCM_CONFIG XDG_CONFIG_HOME
  HOME="$TMP/home" run resolve_config_path
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/home/.config/rcm/workspaces.json" ]
}

@test "resolve_config_path errors when no config can be found" {
  source "$RCM_LIB/config.sh"
  unset RCM_CONFIG XDG_CONFIG_HOME
  HOME="$TMP/empty" run resolve_config_path
  [ "$status" -ne 0 ]
  [[ "$output" == *"no config found"* ]]
}

@test "load_config returns workspaces as TSV (name<TAB>path)" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{
  "defaults": {"distro": "Ubuntu"},
  "workspaces": [
    {"name": "a", "path": "/tmp/a"},
    {"name": "b", "path": "/tmp/b"}
  ]
}
EOF
  result=$(load_config "$TMP/c.json")
  [ "$result" = "$(printf 'a\t/tmp/a\nb\t/tmp/b')" ]
}

@test "config_distro extracts defaults.distro" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"defaults": {"distro": "Ubuntu-22.04"}, "workspaces": [{"name":"x","path":"/x"}]}
EOF
  result=$(config_distro "$TMP/c.json")
  [ "$result" = "Ubuntu-22.04" ]
}

@test "config_distro returns empty string when not set" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"workspaces": [{"name":"x","path":"/x"}]}
EOF
  result=$(config_distro "$TMP/c.json")
  [ -z "$result" ]
}

@test "load_config errors on duplicate names" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"workspaces": [{"name":"a","path":"/x"},{"name":"a","path":"/y"}]}
EOF
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"duplicate name"* ]]
}

@test "load_config errors on empty workspaces array" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"workspaces": []}
EOF
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"empty"* ]]
}

@test "load_config errors when workspaces key missing" {
  source "$RCM_LIB/config.sh"
  echo '{}' > "$TMP/c.json"
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
}

@test "load_config errors on workspace missing name" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"workspaces": [{"path":"/x"}]}
EOF
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing"* ]]
}

@test "load_config errors on workspace missing path" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{"workspaces": [{"name":"a"}]}
EOF
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing"* ]]
}

@test "load_config errors on invalid JSON" {
  source "$RCM_LIB/config.sh"
  echo 'not json' > "$TMP/c.json"
  run load_config "$TMP/c.json"
  [ "$status" -ne 0 ]
}

@test "load_config resolves relative paths against defaults.base_path" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{
  "defaults": {"base_path": "/Users/x/repos"},
  "workspaces": [
    {"name": "a", "path": "someorg/cc-ch-ws-delta"},
    {"name": "b", "path": "someorg/cc-ch-ws-gamma"}
  ]
}
EOF
  result=$(load_config "$TMP/c.json")
  expected=$(printf 'a\t/Users/x/repos/someorg/cc-ch-ws-delta\nb\t/Users/x/repos/someorg/cc-ch-ws-gamma')
  [ "$result" = "$expected" ]
}

@test "load_config keeps absolute paths unchanged when base_path is set" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{
  "defaults": {"base_path": "/Users/x/repos"},
  "workspaces": [
    {"name": "a", "path": "/absolute/path"},
    {"name": "b", "path": "relative/path"}
  ]
}
EOF
  result=$(load_config "$TMP/c.json")
  expected=$(printf 'a\t/absolute/path\nb\t/Users/x/repos/relative/path')
  [ "$result" = "$expected" ]
}

@test "load_config strips trailing slash from base_path" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{
  "defaults": {"base_path": "/Users/x/repos/"},
  "workspaces": [{"name": "a", "path": "foo/bar"}]
}
EOF
  result=$(load_config "$TMP/c.json")
  [ "$result" = "$(printf 'a\t/Users/x/repos/foo/bar')" ]
}

@test "load_config emits relative path as-is when base_path is unset" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/c.json" <<'EOF'
{
  "workspaces": [{"name": "a", "path": "relative/only"}]
}
EOF
  result=$(load_config "$TMP/c.json")
  [ "$result" = "$(printf 'a\trelative/only')" ]
}

@test "validate_session_name rejects empty" {
  source "$RCM_LIB/config.sh"
  run validate_session_name ""
  [ "$status" -ne 0 ]
  [[ "$output" == *"must not be empty"* ]]
}

@test "validate_session_name rejects shell-quote characters" {
  source "$RCM_LIB/config.sh"
  run validate_session_name "bad'name"
  [ "$status" -ne 0 ]
  [[ "$output" == *"quotes"* ]]
}

@test "validate_session_name rejects regex metacharacters" {
  source "$RCM_LIB/config.sh"
  for bad in "foo.bar" "foo*" "a[1]" "alt(a)" "x+y" "q?" "or|else" "anchor^"; do
    run validate_session_name "$bad"
    [ "$status" -ne 0 ]
    [[ "$output" == *"regex"* ]]
  done
}

@test "validate_session_name rejects slash (path separator)" {
  source "$RCM_LIB/config.sh"
  for bad in "foo/bar" "/abs" "trailing/" "a/b/c"; do
    run validate_session_name "$bad"
    [ "$status" -ne 0 ]
    [[ "$output" == *"path separator"* ]] || [[ "$output" == *"/"* ]]
  done
}

@test "validate_session_name rejects TAB and newline" {
  source "$RCM_LIB/config.sh"
  run validate_session_name "$(printf 'foo\tbar')"
  [ "$status" -ne 0 ]
  [[ "$output" == *"TAB"* ]]
  run validate_session_name "$(printf 'foo\nbar')"
  [ "$status" -ne 0 ]
  [[ "$output" == *"TAB"* ]] || [[ "$output" == *"newline"* ]]
}

@test "validate_session_name accepts plain identifiers" {
  source "$RCM_LIB/config.sh"
  run validate_session_name "my-repo"
  [ "$status" -eq 0 ]
  run validate_session_name "snake_case"
  [ "$status" -eq 0 ]
  run validate_session_name "alpha-beta_1"
  [ "$status" -eq 0 ]
}

@test "validate_session_path allows dots but rejects shell-quote chars" {
  source "$RCM_LIB/config.sh"
  run validate_session_path "/home/u/repo.with.dots"
  [ "$status" -eq 0 ]
  run validate_session_path "/has'quote/path"
  [ "$status" -ne 0 ]
}

@test "load_config rejects workspace names containing regex metacharacters" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/bad.json" <<JSON
{
  "defaults": {"distro": "Ubuntu"},
  "workspaces": [
    {"name": "ok-one", "path": "/x"},
    {"name": "bad.name", "path": "/y"}
  ]
}
JSON
  run load_config "$TMP/bad.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
}

@test "load_config rejects workspace name containing a literal TAB" {
  source "$RCM_LIB/config.sh"
  # Use jq to build a JSON with an embedded literal tab in the name
  jq -n '{defaults:{distro:"Ubuntu"}, workspaces:[{name:"foo\tbar", path:"/x"}]}' > "$TMP/tabname.json"
  run load_config "$TMP/tabname.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"TAB"* ]] || [[ "$output" == *"newline"* ]]
}

@test "load_config rejects workspace path containing a literal newline" {
  source "$RCM_LIB/config.sh"
  jq -n '{defaults:{distro:"Ubuntu"}, workspaces:[{name:"ok", path:"/has\nnewline"}]}' > "$TMP/nlpath.json"
  run load_config "$TMP/nlpath.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"TAB"* ]] || [[ "$output" == *"newline"* ]]
}

@test "load_config emits suffixed names when defaults.name_suffix is set" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/sfx.json" <<JSON
{
  "defaults": {"distro": "Ubuntu", "name_suffix": "dev"},
  "workspaces": [
    {"name": "alpha", "path": "/x"},
    {"name": "beta", "path": "/y"}
  ]
}
JSON
  result=$(load_config "$TMP/sfx.json")
  [[ "$result" == *"alpha-dev"* ]]
  [[ "$result" == *"beta-dev"* ]]
  [[ "$result" != *"alpha	/x"* ]]
}

@test "load_config emits bare names when name_suffix is empty/unset" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/nosfx.json" <<JSON
{
  "defaults": {"distro": "Ubuntu"},
  "workspaces": [{"name": "alpha", "path": "/x"}]
}
JSON
  result=$(load_config "$TMP/nosfx.json")
  [ "$result" = "$(printf 'alpha\t/x')" ]
}

@test "load_config rejects name_suffix containing regex metacharacters" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/badsfx.json" <<JSON
{
  "defaults": {"distro": "Ubuntu", "name_suffix": "bad.suffix"},
  "workspaces": [{"name": "alpha", "path": "/x"}]
}
JSON
  run load_config "$TMP/badsfx.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"regex"* ]]
}

@test "config_name_suffix prints the configured value" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/sfx2.json" <<JSON
{"defaults":{"name_suffix":"mac"},"workspaces":[{"name":"x","path":"/y"}]}
JSON
  [ "$(config_name_suffix "$TMP/sfx2.json")" = "mac" ]
}

@test "config_permission_mode prints the configured value" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/pm.json" <<JSON
{"defaults":{"permission_mode":"auto"},"workspaces":[{"name":"x","path":"/y"}]}
JSON
  [ "$(config_permission_mode "$TMP/pm.json")" = "auto" ]
}

# --- YAML config support ---

@test "config_normalize_to_json returns path unchanged for .json" {
  source "$RCM_LIB/config.sh"
  result=$(config_normalize_to_json "$TMP/some.json")
  [ "$result" = "$TMP/some.json" ]
}

@test "config_normalize_to_json converts .yaml via yq" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/in.yaml" <<'YAML'
defaults:
  distro: Ubuntu
workspaces:
  - name: alpha
    path: /a
YAML
  json_path=$(config_normalize_to_json "$TMP/in.yaml")
  [ -f "$json_path" ]
  [ "$(jq -r '.defaults.distro' "$json_path")" = "Ubuntu" ]
  [ "$(jq -r '.workspaces[0].name' "$json_path")" = "alpha" ]
}

@test "config_normalize_to_json also handles .yml" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/in.yml" <<'YAML'
defaults: {distro: Ubuntu}
workspaces:
  - {name: only, path: /o}
YAML
  json_path=$(config_normalize_to_json "$TMP/in.yml")
  [ -f "$json_path" ]
  [ "$(jq -r '.workspaces[0].name' "$json_path")" = "only" ]
}

@test "config_normalize_to_json strips YAML comments" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/with-comments.yaml" <<'YAML'
# top-level comment
defaults:
  distro: Ubuntu  # inline
workspaces:
  - name: live
    path: /l
  # the entry below is temporarily disabled:
  # - name: hidden
  #   path: /h
YAML
  json_path=$(config_normalize_to_json "$TMP/with-comments.yaml")
  # Exactly one workspace survives (the commented one is invisible)
  [ "$(jq -r '.workspaces | length' "$json_path")" = "1" ]
  [ "$(jq -r '.workspaces[0].name' "$json_path")" = "live" ]
}

@test "config_normalize_to_json reports yq parse error" {
  source "$RCM_LIB/config.sh"
  echo "this: is: invalid: yaml" > "$TMP/bad.yaml"
  run config_normalize_to_json "$TMP/bad.yaml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"failed to parse YAML config"* ]]
}

@test "load_config works end-to-end on a YAML config" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/ws.yaml" <<'YAML'
defaults:
  distro: Ubuntu
  base_path: /repos
workspaces:
  - name: a
    path: a
  - name: b
    path: /abs/b
YAML
  json_path=$(config_normalize_to_json "$TMP/ws.yaml")
  result=$(load_config "$json_path")
  [[ "$result" == *"a	/repos/a"* ]]
  [[ "$result" == *"b	/abs/b"* ]]
}

@test "resolve_config_path falls back to .yaml when .json is absent" {
  source "$RCM_LIB/config.sh"
  unset RCM_CONFIG
  export XDG_CONFIG_HOME="$TMP/xdg"
  mkdir -p "$XDG_CONFIG_HOME/rcm"
  echo "defaults: {distro: Ubuntu}" > "$XDG_CONFIG_HOME/rcm/workspaces.yaml"
  result=$(resolve_config_path)
  [ "$result" = "$XDG_CONFIG_HOME/rcm/workspaces.yaml" ]
}

@test "resolve_config_path prefers .json over .yaml when both exist" {
  source "$RCM_LIB/config.sh"
  unset RCM_CONFIG
  export XDG_CONFIG_HOME="$TMP/xdg2"
  mkdir -p "$XDG_CONFIG_HOME/rcm"
  echo "{}" > "$XDG_CONFIG_HOME/rcm/workspaces.json"
  echo "defaults: {distro: Ubuntu}" > "$XDG_CONFIG_HOME/rcm/workspaces.yaml"
  result=$(resolve_config_path)
  [ "$result" = "$XDG_CONFIG_HOME/rcm/workspaces.json" ]
}

@test "config_normalize_to_json errors when yq is missing" {
  source "$RCM_LIB/config.sh"
  # Skip if yq lives on the minimal system path (we shadow PATH with /bin
  # + /usr/bin below to keep `bash` itself reachable, and need yq to be
  # absent from those dirs for this assertion to mean anything).
  if [ -x "/bin/yq" ] || [ -x "/usr/bin/yq" ]; then
    skip "yq present in /bin or /usr/bin; cannot construct a yq-less PATH that still has bash"
  fi
  echo "defaults: {distro: Ubuntu}" > "$TMP/needs-yq.yaml"
  run env PATH="/usr/bin:/bin" \
    bash -c 'source "'"$RCM_LIB"'"/config.sh && config_normalize_to_json "'"$TMP"'/needs-yq.yaml"'
  [ "$status" -ne 0 ]
  [[ "$output" == *"requires"* ]]
  [[ "$output" == *"yq"* ]]
}

@test "config_normalize_to_json rejects multi-document YAML" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/multi.yaml" <<'YAML'
defaults: {distro: Ubuntu}
workspaces: [{name: a, path: /a}]
---
defaults: {distro: Ubuntu}
workspaces: [{name: b, path: /b}]
YAML
  run config_normalize_to_json "$TMP/multi.yaml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"single document"* ]]
}

# BSD (macOS) mktemp only substitutes X's at the END of the template, so a
# template like `rcm-config.XXXXXX.json` creates a file named literally
# `rcm-config.XXXXXX.json` and every later call dies with "File exists".
# GNU mktemp accepts the trailing suffix, which is why this only broke on mac.
@test "config_normalize_to_json creates a unique temp file on BSD and GNU mktemp" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/one.yaml" <<'YAML'
defaults: {distro: Ubuntu}
workspaces:
  - {name: only, path: /o}
YAML
  cp "$TMP/one.yaml" "$TMP/two.yaml"
  local p1 p2
  p1=$(config_normalize_to_json "$TMP/one.yaml")
  p2=$(config_normalize_to_json "$TMP/two.yaml")
  [[ "$p1" != *XXXXXX* ]]
  [ "$p1" != "$p2" ]
  [ -f "$p1" ]
  [ -f "$p2" ]
  rm -f "$p1" "$p2"
}

@test "config_normalize_to_json fails cleanly when mktemp cannot create a file" {
  source "$RCM_LIB/config.sh"
  cat > "$TMP/in.yaml" <<'YAML'
defaults: {distro: Ubuntu}
workspaces:
  - {name: only, path: /o}
YAML
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/mktemp" <<'STUB'
#!/usr/bin/env bash
echo "mktemp: simulated failure" >&2
exit 1
STUB
  chmod +x "$TMP/bin/mktemp"
  PATH="$TMP/bin:$PATH" run config_normalize_to_json "$TMP/in.yaml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"temp file"* ]]
}
