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

LIVE() { echo "$HOME/.claude/settings.json"; }
BASEPART='{"theme":"dark","model":"opus","hooks":{"Stop":[{"hooks":[{"command":"a"}]},{"hooks":[{"command":"b"}]}]}}'
setup_rec() { sandbox; part claude 00.json "${1:-$BASEPART}"; printf 'model\n' > "$SB/parts/claude/_machine-owned"; agent_settings reconcile claude >/dev/null; }
edit_live() { local t; t=$(jq -c "$1" "$(LIVE)"); printf '%s\n' "$t" > "$(LIVE)"; }

test_first_run_writes_compiled() {
  sandbox; part claude 00.json "$BASEPART"
  agent_settings reconcile claude >/dev/null
  [ "$(jq -cS . "$(LIVE)")" = "$(agent_settings compile claude | jq -cS .)" ] && [ -s "$XDG_STATE_HOME/agent-settings/claude/reviewed-at" ] \
    && ok first_run || bad first_run
}
test_machine_key_survives() {
  setup_rec; edit_live '.voice={"enabled":true}'
  agent_settings reconcile claude >/dev/null
  jq -e '.voice.enabled == true' "$(LIVE)" >/dev/null && ok machine_key || bad machine_key
}
test_repo_change_propagates() {
  setup_rec; part claude 00.json "${BASEPART/dark/light}"
  agent_settings reconcile claude >/dev/null
  jq -e '.theme == "light"' "$(LIVE)" >/dev/null && ok repo_change || bad repo_change
}
test_repo_removal_propagates() {
  setup_rec; part claude 00.json '{"theme":"dark","model":"opus","hooks":{"Stop":[{"hooks":[{"command":"a"}]}]}}'
  agent_settings reconcile claude >/dev/null
  jq -e '.hooks.Stop | length == 1' "$(LIVE)" >/dev/null && ok repo_removal || bad repo_removal
}
test_machine_entry_survives_removal() {
  setup_rec; edit_live '.hooks.Stop += [{"hooks":[{"command":"moshi"}]}]'
  agent_settings reconcile claude >/dev/null
  jq -e '[.hooks.Stop[].hooks[].command] | index("moshi") != null and length == 3' "$(LIVE)" >/dev/null && ok machine_entry || bad machine_entry
}
test_conflict_repo_wins() {
  setup_rec; edit_live '.theme="solar"'; part claude 00.json "${BASEPART/dark/light}"
  out=$(agent_settings reconcile claude)
  jq -e '.theme == "light"' "$(LIVE)" >/dev/null && grep -q 'conflict claude: ' <<<"$out" && ok conflict || bad "conflict: $out"
}
test_owned_default_when_absent() {
  setup_rec; edit_live 'del(.model)'; agent_settings reconcile claude >/dev/null
  jq -e '.model == "opus"' "$(LIVE)" >/dev/null && ok owned_default || bad owned_default
}
test_owned_never_overwritten() {
  setup_rec; edit_live '.model="fable"'; part claude 00.json "${BASEPART/opus/sonnet}"
  agent_settings reconcile claude >/dev/null
  jq -e '.model == "fable"' "$(LIVE)" >/dev/null && ok owned_kept || bad owned_kept
}
test_reorder_is_not_drift() {
  setup_rec
  jq -c '{hooks: {Stop: (.hooks.Stop | reverse)}, theme, model}' "$(LIVE)" > "$SB/reordered.json"
  a=$(agent_settings compile claude)
  got=$(jq -n -c -L "$ROOT/scripts" --argjson a "$a" --slurpfile l "$SB/reordered.json" 'include "agent-settings"; [drift($a; $l[0]; [])] | length')
  [ "$got" = 0 ] && ok reorder || bad "reorder: $got"
}
test_torn_live_aborts() {
  setup_rec; printf '{"a":' > "$(LIVE)"; cp "$(LIVE)" "$SB/torn"; cp "$XDG_STATE_HOME/agent-settings/claude/applied.json" "$SB/applied"
  agent_settings reconcile claude >/dev/null 2>&1; rc=$?
  [ $rc -ne 0 ] && cmp -s "$(LIVE)" "$SB/torn" && cmp -s "$XDG_STATE_HOME/agent-settings/claude/applied.json" "$SB/applied" && ok torn_live || bad "torn_live: $rc"
}
test_empty_live_aborts() {
  setup_rec; : > "$(LIVE)"
  agent_settings reconcile claude >/dev/null 2>&1; rc=$?
  [ $rc -ne 0 ] && [ ! -s "$(LIVE)" ] && ok empty_live || bad "empty_live: $rc"
}
test_missing_live_restores_backup() {
  setup_rec; edit_live '.voice=1'; agent_settings reconcile claude >/dev/null
  rm "$(LIVE)"; out=$(agent_settings reconcile claude)
  jq -e '.voice == 1' "$(LIVE)" >/dev/null && grep -q 'restored claude from' <<<"$out" && ok restore_backup || bad "restore_backup: $out"
}
test_restore_keeps_repo_changes() { # restore uses what reconcile last wrote, not the pre-write backup
  setup_rec '{"theme":"dark","h":["a"]}'; part claude 00.json '{"theme":"light","h":["a","X"]}'
  agent_settings reconcile claude >/dev/null
  rm "$(LIVE)"; agent_settings reconcile claude >/dev/null
  jq -e '.theme == "light" and .h == ["a","X"]' "$(LIVE)" >/dev/null && [ "$(jq -cS . "$(LIVE)")" = "$(jq -cS . "$XDG_STATE_HOME/agent-settings/claude/applied.json")" ] \
    && ok restore_repo_changes || bad "restore_repo_changes: $(cat "$(LIVE)")"
}
test_object_turned_scalar_is_conflict() { # a repo-side type change under a machine edit must not abort reconcile
  setup_rec '{"theme":"dark","a":{"b":1}}'; edit_live '.a.b=2'; part claude 00.json '{"theme":"dark","a":5}'
  out=$(agent_settings reconcile claude 2>&1); rc=$?
  [ $rc -eq 0 ] && jq -e '.a == 5' "$(LIVE)" >/dev/null && grep -q 'conflict claude: a.b ' <<<"$out" \
    && ok object_to_scalar || bad "object_to_scalar: $rc $out"
}
test_symlink_live_replaced() {
  setup_rec; mv "$(LIVE)" "$SB/real.json"; ln -s "$SB/real.json" "$(LIVE)"
  agent_settings reconcile claude >/dev/null
  [ -f "$(LIVE)" ] && [ ! -L "$(LIVE)" ] && ok symlink_replaced || bad symlink_replaced
}
test_tracked_live_skipped() {
  sandbox; part claude 00.json "$BASEPART"
  mkdir -p "$SB/repo" "$HOME/.claude"; echo '{"x":1}' > "$SB/repo/settings.json"
  git -C "$SB/repo" init -q; git -C "$SB/repo" add settings.json
  git -C "$SB/repo" -c user.name=t -c user.email=t@t.invalid commit -q -m t
  ln -s "$SB/repo/settings.json" "$(LIVE)"
  out=$(agent_settings reconcile claude)
  grep -q '^skip claude:' <<<"$out" && [ "$(cat "$SB/repo/settings.json")" = '{"x":1}' ] && ok tracked_skipped || bad "tracked_skipped: $out"
}
test_no_parts_untouched() {
  sandbox; mkdir -p "$HOME/.codex"; echo '{"keep":1}' > "$HOME/.codex/hooks.json"
  agent_settings reconcile codex >/dev/null
  [ "$(cat "$HOME/.codex/hooks.json")" = '{"keep":1}' ] && ok no_parts_untouched || bad no_parts_untouched
}
test_reconcile_idempotent() {
  setup_rec; edit_live '.voice=1'; agent_settings reconcile claude >/dev/null; cp "$(LIVE)" "$SB/first"
  agent_settings reconcile claude >/dev/null
  cmp -s "$(LIVE)" "$SB/first" && ok idempotent || bad idempotent
}
test_backups_pruned_to_20() {
  setup_rec; bd="$XDG_STATE_HOME/agent-settings/claude/backups"; mkdir -p "$bd"
  for i in $(seq -w 1 24); do echo '{}' > "$bd/199901010000$i.json"; done
  agent_settings reconcile claude >/dev/null
  n=$(ls "$bd" | wc -l)
  # 24 seeded + 1 new = 25; the 5 oldest go, the real (newest) backup stays.
  [ "$n" -eq 20 ] && [ ! -e "$bd/19990101000005.json" ] && [ -e "$bd/19990101000006.json" ] \
    && [ "$(ls "$bd" | LC_ALL=C sort | tail -n 1)" != 19990101000024.json ] && ok backups_pruned || bad "backups_pruned: $n"
}

test_first_run_with_stub_live() {
  sandbox; part claude 00.json "$BASEPART"; mkdir -p "$HOME/.claude"; echo '{"voice":true}' > "$(LIVE)"
  agent_settings reconcile claude >/dev/null
  jq -e '.voice == true and .theme == "dark" and (.hooks.Stop | length == 2)' "$(LIVE)" >/dev/null && ok stub_live || bad stub_live
}
test_readonly_live_dir_fails() {
  setup_rec; edit_live '.voice=1'; part claude 00.json "${BASEPART/dark/light}"
  cp "$XDG_STATE_HOME/agent-settings/claude/applied.json" "$SB/applied"
  chmod a-w "$HOME/.claude"
  agent_settings reconcile >/dev/null 2>&1; rc=$?
  chmod u+w "$HOME/.claude"
  [ $rc -ne 0 ] && cmp -s "$XDG_STATE_HOME/agent-settings/claude/applied.json" "$SB/applied" && ok readonly_dir || bad "readonly_dir: $rc"
}

BELL='{"hooks":{"Stop":[{"hooks":[{"command":"bell"}]}]}}'
# id_of <tool> <review-line pattern>
id_of() { agent_settings review "$1" | grep -E "$2" | head -n 1 | cut -d' ' -f2; }

test_machine_entry_removal_survives() {
  setup_rec; edit_live '.hooks.Stop |= map(select(.hooks[0].command != "b"))'
  agent_settings reconcile claude >/dev/null
  jq -e '[.hooks.Stop[].hooks[].command] | index("b") == null' "$(LIVE)" >/dev/null && ok machine_entry_removal || bad machine_entry_removal
}
test_review_lists_items() {
  setup_rec; edit_live '.voice={"enabled":true}'
  agent_settings review claude | grep -qE '^claude [0-9a-f]{8} add voice ' && ok review_lists || bad review_lists
}
test_review_ids_stable() {
  setup_rec; edit_live '.voice={"enabled":true}'
  [ "$(agent_settings review claude)" = "$(agent_settings review claude)" ] && ok ids_stable || bad ids_stable
}
test_owned_not_listed() {
  setup_rec; edit_live '.model="fable"'
  [ "$(agent_settings review claude)" = "claude: no drift" ] && ok owned_not_listed || bad owned_not_listed
}
test_review_states() {
  sandbox; part claude 00.json "$BASEPART"
  a=$(agent_settings review claude); b=$(agent_settings review codex)
  [ "$a" = "claude: not reconciled yet" ] && grep -q '^skip codex:' <<<"$b" && ok review_states || bad "review_states: $a / $b"
}
test_review_writes_reviewed_at() {
  setup_rec; echo 1 > "$XDG_STATE_HOME/agent-settings/claude/reviewed-at"
  agent_settings review claude >/dev/null
  [ "$(cat "$XDG_STATE_HOME/agent-settings/claude/reviewed-at")" -gt 1000 ] && ok reviewed_at || bad reviewed_at
}
test_adopt_writes_part() {
  setup_rec; edit_live '.voice={"enabled":true}'
  id=$(id_of claude ' add voice ')
  agent_settings adopt claude "$id" 30-voice.json >/dev/null
  [ "$(jq -cS . "$SB/parts/claude/30-voice.json")" = '{"voice":{"enabled":true}}' ] \
    && [ "$(agent_settings review claude)" = "claude: no drift" ] && ok adopt_part || bad adopt_part
}
test_adopt_entry_appends() {
  setup_rec; edit_live '.hooks.Stop += [{"hooks":[{"command":"moshi"}]}]'
  id=$(id_of claude ' add hooks.Stop ')
  agent_settings adopt claude "$id" 30-moshi.json >/dev/null
  [ "$(jq -c . "$SB/parts/claude/30-moshi.json")" = '{"hooks":{"Stop":[{"hooks":[{"command":"moshi"}]}]}}' ] \
    && [ "$(agent_settings review claude)" = "claude: no drift" ] && ok adopt_entry || bad adopt_entry
}
test_adopt_removal_edits_part() {
  setup_rec; part claude 40-tmux-bell.json "$BELL"; agent_settings reconcile claude >/dev/null
  edit_live '.hooks.Stop |= map(select(.hooks[0].command != "bell"))'
  id=$(id_of claude ' remove hooks.Stop ')
  agent_settings adopt claude "$id" >/dev/null
  jq -e '.hooks.Stop | length == 0' "$SB/parts/claude/40-tmux-bell.json" >/dev/null \
    && [ "$(agent_settings review claude)" = "claude: no drift" ] && ok adopt_removal || bad adopt_removal
}
test_adopt_removal_without_part_fails() {
  setup_rec; edit_live 'del(.theme)'; id=$(id_of claude ' remove theme ')
  part claude 00.json '{"model":"opus","hooks":{"Stop":[{"hooks":[{"command":"a"}]},{"hooks":[{"command":"b"}]}]}}'
  agent_settings adopt claude "$id" >/dev/null 2>&1; [ $? -ne 0 ] && ok adopt_no_part || bad adopt_no_part
}
test_keep_addition_local() {
  setup_rec; edit_live '.voice={"enabled":true}'
  agent_settings keep claude "$(id_of claude ' add voice ')" >/dev/null
  jq -e '.voice.enabled' "$XDG_STATE_HOME/agent-settings/claude/local.json" >/dev/null \
    && [ "$(agent_settings review claude)" = "claude: no drift" ] && jq -e '.voice.enabled' "$(LIVE)" >/dev/null \
    && ok keep_add || bad keep_add
}
test_keep_removal_tombstone() {
  setup_rec; part claude 40-tmux-bell.json "$BELL"; agent_settings reconcile claude >/dev/null
  edit_live '.hooks.Stop |= map(select(.hooks[0].command != "bell"))'
  agent_settings keep claude "$(id_of claude ' remove hooks.Stop ')" >/dev/null
  agent_settings reconcile claude >/dev/null
  jq -e 'length == 1' "$XDG_STATE_HOME/agent-settings/claude/tombstones.json" >/dev/null \
    && ! grep -q bell "$(LIVE)" && [ "$(agent_settings review claude)" = "claude: no drift" ] \
    && ok keep_removal || bad keep_removal
}
test_drop_addition() {
  setup_rec; edit_live '.voice={"enabled":true}'
  agent_settings drop claude "$(id_of claude ' add voice ')" >/dev/null
  jq -e 'has("voice") | not' "$(LIVE)" >/dev/null && ok drop_add || bad drop_add
}
test_drop_change() {
  setup_rec; edit_live '.theme="solar"'
  agent_settings drop claude "$(id_of claude ' change theme ')" >/dev/null
  jq -e '.theme == "dark"' "$(LIVE)" >/dev/null && ok drop_change || bad drop_change
}
test_drop_removal_restores() {
  setup_rec; edit_live '.hooks.Stop |= map(select(.hooks[0].command != "b"))'
  agent_settings drop claude "$(id_of claude ' remove hooks.Stop ')" >/dev/null
  jq -e '[.hooks.Stop[].hooks[].command] | index("b") != null' "$(LIVE)" >/dev/null && ok drop_removal || bad drop_removal
}
test_failed_adopt_keeps_target() { # a jq runtime error must not truncate the tracked part
  setup_rec '{"theme":"dark","a":{"b":1}}'; edit_live '.a.b=2'; id=$(id_of claude ' change a.b ')
  part claude 30-x.json '{"a":5}'
  cp "$SB/parts/claude/30-x.json" "$SB/before"
  agent_settings adopt claude "$id" 30-x.json >/dev/null 2>&1; rc=$?
  [ $rc -ne 0 ] && cmp -s "$SB/parts/claude/30-x.json" "$SB/before" && ok failed_adopt || bad "failed_adopt: $rc"
}
test_failed_keep_keeps_target() { # tombstones.json of the wrong shape must survive a failing keep
  setup_rec; edit_live 'del(.theme)'; id=$(id_of claude ' remove theme ')
  echo '{}' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  agent_settings keep claude "$id" >/dev/null 2>&1; rc=$?
  [ $rc -ne 0 ] && [ "$(cat "$XDG_STATE_HOME/agent-settings/claude/tombstones.json")" = '{}' ] && ok failed_keep || bad "failed_keep: $rc"
}
test_keep_change_no_conflict() {
  setup_rec; edit_live '.theme="solar"'
  out=$(agent_settings keep claude "$(id_of claude ' change theme ')")
  jq -e '.theme == "solar"' "$(LIVE)" >/dev/null && ! grep -q conflict <<<"$out" && ok keep_change_no_conflict || bad "keep_change_no_conflict: $out"
}
test_adopt_change_no_conflict() {
  setup_rec; edit_live '.theme="solar"'
  out=$(agent_settings adopt claude "$(id_of claude ' change theme ')" 30-theme.json)
  jq -e '.theme == "solar"' "$(LIVE)" >/dev/null && ! grep -q conflict <<<"$out" && ok adopt_change_no_conflict || bad "adopt_change_no_conflict: $out"
}
test_unknown_id_exit_1() {
  setup_rec; err=$(agent_settings keep claude deadbeef 2>&1); rc=$?
  [ $rc -eq 1 ] && grep -q 'no drift item deadbeef for claude' <<<"$err" && ok unknown_id || bad "unknown_id: $rc $err"
}
test_check_silent_within_7_days() {
  setup_rec; edit_live '.voice=1'; date +%s > "$XDG_STATE_HOME/agent-settings/claude/reviewed-at"
  [ -z "$(agent_settings check)" ] && ok check_recent || bad check_recent
}
test_check_prints_after_7_days() {
  setup_rec; edit_live '.voice=1'; echo $(( $(date +%s) - 604801 )) > "$XDG_STATE_HOME/agent-settings/claude/reviewed-at"
  got=$(agent_settings check); rc=$?
  [ $rc -eq 0 ] && [ "$got" = "settings drift: 1 unreviewed (claude 1). Run: make settings-review" ] && ok check_old || bad "check_old: $got"
}
test_check_silent_no_drift() {
  setup_rec; echo 1 > "$XDG_STATE_HOME/agent-settings/claude/reviewed-at"
  [ -z "$(agent_settings check)" ] && ok check_no_drift || bad check_no_drift
}
# hook_tree <check-stub-body|-> builds hooks/ + scripts/ the way the repo lays them out
hook_tree() {
  sandbox; T="$SB/tree"; mkdir -p "$T/home/.claude/hooks" "$T/scripts"
  cp "$ROOT/home/.claude/hooks/settings-drift.sh" "$T/home/.claude/hooks/"
  if [ "$1" != "-" ]; then printf '#!/bin/bash\n%s\n' "$1" > "$T/scripts/agent-settings"; chmod +x "$T/scripts/agent-settings"; fi
}
test_hook_silent_without_cli() {
  hook_tree -; got=$("$T/home/.claude/hooks/settings-drift.sh" </dev/null 2>&1); rc=$?
  [ $rc -eq 0 ] && [ -z "$got" ] && ok hook_no_cli || bad "hook_no_cli: $rc $got"
}
test_hook_wraps_check_line() {
  hook_tree 'echo "settings drift: 1 unreviewed (claude 1). Run: make settings-review"'
  got=$("$T/home/.claude/hooks/settings-drift.sh" </dev/null); rc=$?
  [ $rc -eq 0 ] && [ "$(jq -r .systemMessage <<<"$got")" = "settings drift: 1 unreviewed (claude 1). Run: make settings-review" ] && ok hook_wraps || bad "hook_wraps: $rc $got"
}
test_hook_silent_when_check_quiet() {
  hook_tree 'exit 0'; got=$("$T/home/.claude/hooks/settings-drift.sh" </dev/null 2>&1); rc=$?
  [ $rc -eq 0 ] && [ -z "$got" ] && ok hook_quiet || bad "hook_quiet: $rc $got"
}
test_hook_silent_when_check_fails() {
  hook_tree 'echo boom; exit 3'; got=$("$T/home/.claude/hooks/settings-drift.sh" </dev/null 2>&1); rc=$?
  [ $rc -eq 0 ] && [ -z "$got" ] && ok hook_fails || bad "hook_fails: $rc $got"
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
test_first_run_writes_compiled
test_machine_key_survives
test_repo_change_propagates
test_repo_removal_propagates
test_machine_entry_survives_removal
test_conflict_repo_wins
test_owned_default_when_absent
test_owned_never_overwritten
test_reorder_is_not_drift
test_torn_live_aborts
test_empty_live_aborts
test_missing_live_restores_backup
test_restore_keeps_repo_changes
test_object_turned_scalar_is_conflict
test_symlink_live_replaced
test_tracked_live_skipped
test_no_parts_untouched
test_reconcile_idempotent
test_backups_pruned_to_20
test_first_run_with_stub_live
test_readonly_live_dir_fails
test_machine_entry_removal_survives
test_review_lists_items
test_review_ids_stable
test_owned_not_listed
test_review_states
test_review_writes_reviewed_at
test_adopt_writes_part
test_adopt_entry_appends
test_adopt_removal_edits_part
test_adopt_removal_without_part_fails
test_keep_addition_local
test_keep_removal_tombstone
test_drop_addition
test_drop_change
test_drop_removal_restores
test_failed_adopt_keeps_target
test_failed_keep_keeps_target
test_keep_change_no_conflict
test_adopt_change_no_conflict
test_unknown_id_exit_1
test_check_silent_within_7_days
test_check_prints_after_7_days
test_check_silent_no_drift
test_hook_silent_without_cli
test_hook_wraps_check_line
test_hook_silent_when_check_quiet
test_hook_silent_when_check_fails

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
