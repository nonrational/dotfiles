#!/bin/bash
# Tests for scripts/agent-settings. Everything runs under a mktemp sandbox whose
# path contains a space, so every test also covers a $HOME with a space.
set -u -o pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/test-agent-settings.XXXXXX")"
BASE="$(cd "$BASE" && pwd)"
trap 'rm -rf "$BASE"' EXIT

pass=0
fail=0
sb_count=0

ok()  { pass=$((pass + 1)); echo "PASS: $1"; }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; }

sandbox() {
    sb_count=$((sb_count + 1))
    SB="$BASE/sb $sb_count"
    mkdir -p "$SB/home" "$SB/state" "$SB/parts"
    export HOME="$SB/home" XDG_STATE_HOME="$SB/state" AGENT_SETTINGS_BASE="$SB/parts"
    unset AGENT_SETTINGS_PATH
}

# part <tool> <file> <json>
part() {
    mkdir -p "$AGENT_SETTINGS_BASE/$1"
    printf '%s\n' "$3" > "$AGENT_SETTINGS_BASE/$1/$2"
}

agent_settings() { "$ROOT/scripts/agent-settings" "$@"; }

test_merge_rules() {   # objects deep-merge, later scalar wins, arrays concat + dedupe in order
  sandbox
  part claude 00-a.json '{"a":{"x":1,"y":1},"s":"one","arr":[1,2]}'
  part claude 10-b.json '{"a":{"y":2},"s":"two","arr":[2,3]}'
  got=$(agent_settings compile claude | jq -cS .)
  [ "$got" = '{"a":{"x":1,"y":2},"arr":[1,2,3],"s":"two"}' ] && ok merge_rules || bad "merge_rules: $got"
}
test_search_path_order() {  # AGENT_SETTINGS_PATH dirs merge after the base
  sandbox; part claude 00.json '{"s":"base"}'
  mkdir -p "$SB/fork/claude"; echo '{"s":"fork"}' > "$SB/fork/claude/00.json"
  got=$(AGENT_SETTINGS_PATH="$SB/fork" agent_settings compile claude | jq -r .s)
  [ "$got" = fork ] && ok search_path || bad "search_path: $got"
}
test_underscore_files_skipped() { # _machine-owned is not a part
  sandbox; part claude 00.json '{"s":1}'; part claude _skip.json '{"s":2}'
  printf 'model\n' > "$SB/parts/claude/_machine-owned"
  got=$(agent_settings compile claude | jq -r .s)
  [ "$got" = 1 ] && ok underscore || bad "underscore: $got"
}
test_stale_tombstone_noop() {
  sandbox; part claude 00.json '{"k":"str","h":5}'
  mkdir -p "$XDG_STATE_HOME/agent-settings/claude"
  echo '[{"op":"remove","path":["k","a"]},{"op":"remove","path":["h"],"entry":"x"}]' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  [ "$(agent_settings compile claude | jq -cS .)" = '{"h":5,"k":"str"}' ] && ok stale_tombstone || bad stale_tombstone
}
test_malformed_tombstone_names_file() {
  sandbox; part claude 00.json '{"s":1}'
  mkdir -p "$XDG_STATE_HOME/agent-settings/claude"
  echo '[{"op":"remove"}]' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  err=$(agent_settings compile claude 2>&1 >/dev/null); rc=$?
  [ $rc -ne 0 ] && grep -q 'tombstones.json' <<<"$err" && ok bad_tombstone || bad "bad_tombstone: $rc $err"
}
test_local_and_tombstones() { # local.json merges last; tombstones remove; --no-local ignores both
  sandbox; part claude 00.json '{"s":1,"h":["a","b"]}'
  mkdir -p "$XDG_STATE_HOME/agent-settings/claude"
  echo '{"v":true}' > "$XDG_STATE_HOME/agent-settings/claude/local.json"
  echo '[{"op":"remove","path":["h"],"entry":"a"}]' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  [ "$(agent_settings compile claude | jq -cS .)" = '{"h":["b"],"s":1,"v":true}' ] && ok local || bad local
  [ "$(agent_settings compile --no-local claude | jq -cS .)" = '{"h":["a","b"],"s":1}' ] && ok no_local || bad no_local
}
test_key_tombstone() {
  sandbox; part claude 00.json '{"s":1,"k":{"a":1,"b":2}}'
  mkdir -p "$XDG_STATE_HOME/agent-settings/claude"
  echo '[{"op":"remove","path":["k","a"],"value":1}]' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  [ "$(agent_settings compile claude | jq -cS .)" = '{"k":{"b":2},"s":1}' ] && ok key_tombstone || bad key_tombstone
}
test_no_parts_exit_1() { sandbox; agent_settings compile codex >/dev/null 2>&1; [ $? -eq 1 ] && ok no_parts || bad no_parts; }
test_unknown_tool_exit_2() { sandbox; agent_settings compile vim >/dev/null 2>&1; [ $? -eq 2 ] && ok unknown || bad unknown; }
test_bad_part_names_file() {
  sandbox; part claude 00.json '{"s":1}'; printf '{"s":' > "$SB/parts/claude/10-bad.json"
  err=$(agent_settings compile claude 2>&1 >/dev/null); rc=$?
  [ $rc -ne 0 ] && grep -q '10-bad.json' <<<"$err" && ok bad_part || bad "bad_part: $rc $err"
}

test_merge_rules
test_search_path_order
test_underscore_files_skipped
test_local_and_tombstones
test_key_tombstone
test_stale_tombstone_noop
test_malformed_tombstone_names_file
test_no_parts_exit_1
test_unknown_tool_exit_2
test_bad_part_names_file

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
