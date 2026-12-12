# Composable Agent Settings, Piece 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `settings.d/` parts for Claude and Antigravity and the `scripts/agent-settings` CLI (compile, reconcile, review, adopt, keep, drop, check) to this repo, while `settings.json` files stay tracked.

**Architecture:** A bash dispatcher (`scripts/agent-settings`) does file and state handling; a jq module (`scripts/agent-settings.jq`) holds the merge, drift, and three-way apply logic. The tracked `settings.json` files become compile outputs, and a preflight check holds them equal to the parts. Reconcile is wired into `make deploy` but skips any live path git tracks, so piece 1 changes nothing on a deployed machine.

**Tech Stack:** bash, jq, git, make. Tests are plain bash in the style of `test/test_exe_box.sh`.

**Spec:** `docs/superpowers/specs/2026-12-12-composable-agent-settings-design.md` (piece 1 only; read the whole spec, implement only piece 1).

## Global Constraints

- Shebang `#!/bin/bash`, and bash 3.2 compatible (macOS `/bin/bash`): no `mapfile`, no associative arrays, no `${var,,}`.
- jq: use only builtins present in jq 1.6 (no `pick`, `abs`, `ltrimstr` is fine).
- Tools and live paths, relative to `$HOME`: `claude` → `.claude/settings.json`; `agy` → `.gemini/antigravity-cli/settings.json`; `codex` → `.codex/hooks.json`.
- State root: `${XDG_STATE_HOME:-$HOME/.local/state}/agent-settings/<tool>/` holding `applied.json`, `local.json`, `tombstones.json`, `reviewed-at` (epoch seconds), `backups/<YYYYmmddTHHMMSS>.json`. Keep the newest 20 backups.
- Parts search path: `${AGENT_SETTINGS_BASE:-<dir of the resolved script>/../settings.d}`, then each dir in colon-separated `AGENT_SETTINGS_PATH`. Parts are `<dir>/<tool>/*.json` in lexical order per dir, dirs in path order. Files starting with `_` are not parts. `_machine-owned` lists one top-level key per line; lists from all dirs union.
- Machine-owned keys (human's choice): `claude`: `model`, `modelSettings`, `effortLevel`, `enabledPlugins`; `agy`: `trustedWorkspaces`, `model`.
- Review reminder threshold: 7 days.
- Every write to live or state is temp file + `mv`. Any JSON parse failure aborts the command with no write and a nonzero exit.
- Tests never touch the real `$HOME` and `unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE` at the top.
- Comments say why, not what. No "gate" in prose or comments. Commit messages: plain sentences, no conventional prefixes, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Key and array-entry order.** A tool that re-sorts keys or reorders array entries in live has made no change; drift must be empty. (Task 3 test `test_reorder_is_not_drift`.)
2. **Empty or truncated live file.** A zero-byte live file (a tool mid-truncate) must abort reconcile with no write, the same as torn JSON. (Task 3 test `test_empty_live_aborts`.)
3. **A broken part.** Invalid JSON in one part must fail `compile` with the part's path in the error, before any write. (Task 1 test `test_bad_part_names_file`.)
4. **Re-running reconcile.** A second reconcile with nothing changed leaves live byte-identical. (Task 3 test `test_reconcile_idempotent`.)
5. **`$HOME` with a space.** Every command works when `$HOME` contains a space. (The shared sandbox in Task 1 uses a path with a space, so every test covers it.)

---

## File Structure

- `scripts/agent-settings` — CLI dispatcher: resolves paths, reads/writes files and state, calls jq.
- `scripts/agent-settings.jq` — jq module (`include "agent-settings";` with `-L scripts`): `merge`, `drift`, `apply_machine`, `apply_tombstones`, `strip_owned`.
- `settings.d/claude/*.json`, `settings.d/claude/_machine-owned` — Claude parts.
- `settings.d/agy/00-base.json`, `settings.d/agy/_machine-owned` — Antigravity parts.
- `home/.claude/hooks/settings-drift.sh` — SessionStart reminder.
- `test/test_agent_settings.sh` — all tests for the above.
- Modify: `Makefile` (test, deploy, preflight, new targets), `home/.claude/settings.json` (regenerated from parts), `CLAUDE.md`.

### Drift item schema (used by Tasks 3 and 4)

A drift item is one JSON object. `path` is a jq path array.

| Case | Item |
|---|---|
| key added on machine | `{"op":"add","path":P,"value":V}` |
| key removed on machine | `{"op":"remove","path":P,"value":<value in applied>}` |
| value changed (scalar, or type differs) | `{"op":"change","path":P,"from":<applied>,"to":<live>}` |
| array entry added | `{"op":"add","path":P,"entry":E}` |
| array entry removed | `{"op":"remove","path":P,"entry":E}` |

Objects recurse; arrays compare by membership (an entry is added if live has it and applied doesn't, and vice versa). An item's **id** is the first 8 hex chars of `git hash-object --stdin` over the item serialized with `jq -cS`.

---

### Task 1: Compile parts

**Files:**
- Create: `scripts/agent-settings`, `scripts/agent-settings.jq`, `test/test_agent_settings.sh`
- Modify: `Makefile` (`test:` add `./test/test_agent_settings.sh`)

**Interfaces:**
- Produces: `agent-settings compile [--no-local] <tool>` prints compiled JSON (2-space indent) to stdout. Without `--no-local`, the result also merges the state's `local.json` last and then applies `tombstones.json`. Exit 2 on an unknown tool; exit 1 when the tool has no parts.
- Produces jq defs: `def merge($a; $b)`; `def apply_tombstones($items)` (removes each `remove` item: deletes the key at `path`, or the `entry` from the array at `path`).
- Produces test helpers in `test/test_agent_settings.sh`: `sandbox` (fresh `$SB` under a base dir whose name contains a space; sets `HOME="$SB/home"`, `XDG_STATE_HOME="$SB/state"`, `AGENT_SETTINGS_BASE="$SB/parts"`, unsets `AGENT_SETTINGS_PATH`), `part <tool> <file> <json>`, `ok`/`bad` counters, final summary exiting nonzero on any failure.

- [ ] **Step 1: Write the failing tests**

```bash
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
  sandbox; part claude 00.json '{"s":1}'; printf 'model\n' > "$SB/parts/claude/_machine-owned"
  agent_settings compile claude >/dev/null && ok underscore || bad underscore
}
test_local_and_tombstones() { # local.json merges last; tombstones remove; --no-local ignores both
  sandbox; part claude 00.json '{"s":1,"h":["a","b"]}'
  mkdir -p "$XDG_STATE_HOME/agent-settings/claude"
  echo '{"v":true}' > "$XDG_STATE_HOME/agent-settings/claude/local.json"
  echo '[{"op":"remove","path":["h"],"entry":"a"}]' > "$XDG_STATE_HOME/agent-settings/claude/tombstones.json"
  [ "$(agent_settings compile claude | jq -cS .)" = '{"h":["b"],"s":1,"v":true}' ] && ok local || bad local
  [ "$(agent_settings compile --no-local claude | jq -cS .)" = '{"h":["a","b"],"s":1}' ] && ok no_local || bad no_local
}
test_no_parts_exit_1() { sandbox; agent_settings compile codex >/dev/null 2>&1; [ $? -eq 1 ] && ok no_parts || bad no_parts; }
test_unknown_tool_exit_2() { sandbox; agent_settings compile vim >/dev/null 2>&1; [ $? -eq 2 ] && ok unknown || bad unknown; }
test_bad_part_names_file() {
  sandbox; part claude 00.json '{"s":1}'; printf '{"s":' > "$SB/parts/claude/10-bad.json"
  err=$(agent_settings compile claude 2>&1 >/dev/null); rc=$?
  [ $rc -ne 0 ] && grep -q '10-bad.json' <<<"$err" && ok bad_part || bad "bad_part: $rc $err"
}
```

`agent_settings` is a test function that runs `"$ROOT/scripts/agent-settings" "$@"`.

- [ ] **Step 2: Run to verify failure**

Run: `./test/test_agent_settings.sh`
Expected: FAIL lines for every test (script missing).

- [ ] **Step 3: Implement `compile` in `scripts/agent-settings` and `merge`/`apply_tombstones` in `scripts/agent-settings.jq`**

`merge`: both objects → recurse per key; both arrays → `$a + $b` with later exact duplicates dropped, first occurrence kept; otherwise `$b`. Validate each part with `jq empty` before merging so the error names the file. Add the Makefile `test:` line.

- [ ] **Step 4: Run to verify pass**

Run: `./test/test_agent_settings.sh`
Expected: all PASS, exit 0.

- [ ] **Step 5: Commit**

```bash
git add scripts/agent-settings scripts/agent-settings.jq test/test_agent_settings.sh Makefile
git commit -m "Compile agent settings from settings.d parts"
```

---

### Task 2: Parts for Claude and Antigravity

**Files:**
- Create: `settings.d/claude/00-base.json`, `10-statusline.json`, `20-session-cost.json`, `21-turn-end.json`, `40-tmux-bell.json`, `50-speak.json`, `settings.d/claude/_machine-owned`, `settings.d/agy/00-base.json`, `settings.d/agy/_machine-owned`
- Modify: `home/.claude/settings.json` (regenerate), `Makefile` (new `check-settings-parts`, add to `preflight`), `CLAUDE.md`

**Interfaces:**
- Consumes: `agent-settings compile --no-local <tool>` (Task 1).
- Produces: `make check-settings-parts`: for `claude` and `agy`, `diff <(agent-settings compile --no-local T | jq -S .) <(git show :<tracked path> | jq -S .)`; prints the diff and fails on any difference. Reads the index, never the live worktree file.

- [ ] **Step 1: Write the parts**

Split the committed `home/.claude/settings.json` by concern:
- `00-base.json`: `syncClaudeAiSkills`, `attribution`, `permissions`, `effortLevel`, `tui`, `skipWorkflowUsageWarning`, `theme`, `agentPushNotifEnabled`, `skipAutoPermissionPrompt`, `model`, `enabledPlugins`.
- `10-statusline.json`: `statusLine`.
- `20-session-cost.json`, `21-turn-end.json`: each `{"hooks":{"Stop":[{"hooks":[<that one command>]}]}}`.
- `40-tmux-bell.json`: the tmux-bell command under both `Stop` and `Notification`.
- `50-speak.json`: `speak-response.sh` under `Stop`; `stop-speech.sh` and `speak-context.sh` under `UserPromptSubmit` (one group, both commands, in that order).
- `_machine-owned`: `model`, `modelSettings`, `effortLevel`, `enabledPlugins`, one per line.

`settings.d/agy/00-base.json` is the committed `home/.gemini/antigravity-cli/settings.json` verbatim; `_machine-owned`: `trustedWorkspaces`, `model`.

- [ ] **Step 2: Add `check-settings-parts` to the Makefile and `preflight`, then run it**

Run: `make check-settings-parts`
Expected: FAIL for `claude` only. The `Stop` hooks were one group of four commands and are now four groups, one command each.

- [ ] **Step 3: Regenerate the tracked Claude file**

Run: `./scripts/agent-settings compile --no-local claude > home/.claude/settings.json`
Review `git diff`: the only changes are key order and the `Stop` hooks split into one group per command. Both forms run every hook, so behavior is the same.

- [ ] **Step 4: Verify**

Run: `git add home/.claude/settings.json && make check-settings-parts && ./test/test_agent_settings.sh`
Expected: check passes for both tools; tests pass.

- [ ] **Step 5: Document in CLAUDE.md**

Add a Commands bullet for `scripts/agent-settings` and `make check-settings-parts`. Add a Gotcha: Claude's and Antigravity's `settings.json` are compiled from `settings.d/<tool>/` (spec link). Edit the part and copy the compile output into the tracked file; editing `settings.json` alone fails preflight.

- [ ] **Step 6: Commit**

```bash
git add settings.d home/.claude/settings.json Makefile CLAUDE.md
git commit -m "Split Claude and Antigravity settings into settings.d parts"
```

---

### Task 3: Reconcile

**Files:**
- Modify: `scripts/agent-settings`, `scripts/agent-settings.jq`, `test/test_agent_settings.sh`, `Makefile` (`deploy:` add `./scripts/agent-settings reconcile` after the existing lines; new `reconcile-settings:` target), `CLAUDE.md` (`make deploy` description)

**Interfaces:**
- Consumes: `compile` (Task 1).
- Produces jq defs: `def drift($a; $l; $owned)` → array of drift items (schema above), excluding top-level keys in `$owned`; `def apply_machine($c; $m)` → `{"result": <json>, "conflicts": [<items where C won>]}`.
- Produces: `agent-settings reconcile [<tool>]`; with no tool, every tool that has parts. Prints `skip <tool>: <reason>` for skipped tools and `conflict <tool>: <path> kept repo value, machine had <json>` per conflict. On first reconcile, writes `reviewed-at` as now.

**Algorithm** (the spec's Reconcile section, made exact):

1. Skip the tool when it has no parts, or when `readlink -f` of the live path is a file git tracks (`git -C <dir> ls-files --error-unmatch`).
2. `C` = `compile <tool>` (with local and tombstones). `A` = `applied.json`, or `C` if absent. `L` = live; if live is absent, the newest backup (print `restored <tool> from <backup>`), else `{}`. A zero-byte or unparseable live file aborts.
3. Back up `L` (only when live existed), prune to 20.
4. `M = drift(A; L; owned)`. `apply_machine(C; M)` starts from `C` and applies each item:
   - add key: set it, unless `C` has the path with a different value (conflict: `C` wins).
   - change: set `to` if `getpath(C) == from`; otherwise conflict.
   - remove key: delete if `getpath(C) == value`; otherwise conflict.
   - add entry: append if absent. Remove entry: remove if present.
5. For each owned key: if `L` has it, copy `L`'s value; else keep `C`'s.
6. If live is a symlink, `rm` it first. Write the result to live, then `C` to `applied.json`.

- [ ] **Step 1: Write the failing tests**

Each test calls `sandbox`, writes parts, runs `reconcile` once to establish `applied.json`, mutates live or parts, reconciles again, and asserts with `jq -e` on live:

```bash
test_first_run_writes_compiled        # no live → live == compile; reviewed-at exists
test_machine_key_survives             # live gains {"voice":{"enabled":true}} → still there after reconcile
test_repo_change_propagates           # part changes "theme" → live has new theme
test_repo_removal_propagates          # part drops a Stop hook entry → live lacks it
test_machine_entry_survives_removal   # moshi-like hook added in live, repo unchanged → still present
test_conflict_repo_wins               # live and part both change "theme" → part's value; stdout has "conflict claude: "
test_owned_default_when_absent        # owned "model" absent in live → part's value written
test_owned_never_overwritten          # live model "fable", part model changes "opus"→"sonnet" → live keeps "fable"
test_reorder_is_not_drift             # live keys re-sorted and Stop groups reversed → drift empty (call jq drift directly)
test_torn_live_aborts                 # live '{"a":' → nonzero exit, live unchanged byte-for-byte, no applied.json change
test_empty_live_aborts                # live zero bytes → same as torn
test_missing_live_restores_backup     # reconcile, add machine key, reconcile, delete live, reconcile → machine key back; stdout has "restored claude from"
test_symlink_live_replaced            # live is a symlink to an untracked file → after reconcile live is a regular file
test_tracked_live_skipped             # live symlinks into a sandbox git repo where the file is tracked → stdout "skip claude:", target unchanged
test_no_parts_untouched               # no codex parts, ~/.codex/hooks.json exists → file unchanged
test_reconcile_idempotent             # two reconciles with no change → live identical (cmp)
test_backups_pruned_to_20             # 25 reconciles → 20 files in backups/
```

- [ ] **Step 2: Run to verify failure**

Run: `./test/test_agent_settings.sh`
Expected: new tests FAIL (`reconcile` unknown); Task 1 tests still PASS.

- [ ] **Step 3: Implement `drift`, `apply_machine` in the jq module and `reconcile` in the CLI**, per the algorithm above. Wire `make deploy` and add `reconcile-settings:`; update CLAUDE.md's `make deploy` line ("apply, re-assert skip-worktree, then reconcile agent settings; reconcile skips tracked live files until piece 2").

- [ ] **Step 4: Run to verify pass**

Run: `./test/test_agent_settings.sh && ./test/test_setup.sh && ./test/test_deploy.sh`
Expected: all PASS. The setup and deploy suites must not change behavior, because their live files are tracked and reconcile skips them.

- [ ] **Step 5: Commit**

```bash
git add scripts test/test_agent_settings.sh Makefile CLAUDE.md
git commit -m "Reconcile compiled agent settings into the live file"
```

---

### Task 4: Review, adopt, keep, drop, check

**Files:**
- Modify: `scripts/agent-settings`, `test/test_agent_settings.sh`, `Makefile` (new `settings-review:`), `CLAUDE.md` (Commands bullet)

**Interfaces:**
- Consumes: `drift`, `reconcile` (Task 3).
- Produces:
  - `review [<tool>]`: one line per item, `<tool> <id> <op> <path as dotted string> <compact value/entry/to>`; prints `<tool>: no drift` when empty, `<tool>: not reconciled yet` when `applied.json` is absent, and `skip <tool>: <reason>` under the same skip rules as reconcile. Writes `reviewed-at` = now for each tool it listed.
  - `adopt <tool> <id> [<part-file>]`: add/change → set the value (or append the entry) in `<part-file>`, a path relative to the base `settings.d/<tool>/` (required; create if missing). Remove → delete the key or entry from whichever base part supplies it (`<part-file>` ignored); error if no part does. Then reconcile that tool.
  - `keep <tool> <id>`: add/change → merge into `local.json`; remove → append the item to `tombstones.json`. Then reconcile that tool.
  - `drop <tool> <id>`: add → delete from live; change → set live back to `from`; remove → restore `value`/`entry` into live. Writes live directly (with a backup), no reconcile.
  - `check`: across tools with parts and an `applied.json`, sum drift; if the sum is > 0 and the oldest `reviewed-at` is more than 7 days (604800 s) ago, print exactly `settings drift: <N> unreviewed (<tool> <n>, ...). Run: make settings-review` and exit 0; otherwise print nothing and exit 0.
  - Unknown id: exit 1, `no drift item <id> for <tool>`.

- [ ] **Step 1: Write the failing tests**

```bash
test_review_lists_items          # machine adds voice → one line matching "^claude [0-9a-f]{8} add voice "
test_review_ids_stable           # two review runs → identical output
test_owned_not_listed            # machine changes model → review says "claude: no drift"
test_adopt_writes_part           # adopt <id> 30-voice.json → settings.d/claude/30-voice.json == {"voice":{...}}; review then "no drift"
test_adopt_removal_edits_part    # machine deletes tmux-bell entry; adopt → entry gone from 40-tmux-bell.json
test_keep_addition_local         # keep → local.json has voice; review "no drift"; live still has voice
test_keep_removal_tombstone      # machine deletes a hook entry; keep → tombstones.json has it; reconcile does not restore it
test_drop_addition               # drop → live lacks voice
test_drop_removal_restores       # machine deletes entry; drop → live has it again
test_unknown_id_exit_1
test_check_silent_within_7_days  # drift present, reviewed-at = now → empty output
test_check_prints_after_7_days   # reviewed-at = now - 604801 → exactly "settings drift: 1 unreviewed (claude 1). Run: make settings-review"
test_check_silent_no_drift       # reviewed-at old, no drift → empty
```

In tests, `adopt` writes under `$AGENT_SETTINGS_BASE`, the sandbox parts dir, never the repo's `settings.d`.

- [ ] **Step 2: Run to verify failure**

Run: `./test/test_agent_settings.sh`
Expected: new tests FAIL; earlier tests PASS.

- [ ] **Step 3: Implement the five subcommands**, add `settings-review:` to the Makefile and a CLAUDE.md Commands bullet naming `make settings-review` and the adopt/keep/drop verbs.

- [ ] **Step 4: Run to verify pass**

Run: `./test/test_agent_settings.sh`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add scripts test/test_agent_settings.sh Makefile CLAUDE.md
git commit -m "Review agent settings drift and adopt, keep, or drop each item"
```

---

### Task 5: SessionStart reminder

**Files:**
- Create: `home/.claude/hooks/settings-drift.sh`, `settings.d/claude/60-settings-drift.json`
- Modify: `home/.claude/settings.json` (regenerate), `test/test_agent_settings.sh`

**Interfaces:**
- Consumes: `agent-settings check` (Task 4).
- Produces: hook script. It finds the CLI at `<dir of readlink -f $0>/../../../scripts/agent-settings`. If that file isn't executable, or `check` fails or prints nothing, the hook prints nothing and exits 0. Otherwise it prints `{"systemMessage": "<check line>"}` built with `jq -n --arg`. Before relying on `systemMessage`, confirm with the `claude-code-guide` agent that a SessionStart hook's `systemMessage` is shown to the user. If it isn't, use the documented field that is.
- `60-settings-drift.json`: `{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"~/.claude/hooks/settings-drift.sh"}]}]}}`.

- [ ] **Step 1: Write the failing tests**

```bash
test_hook_silent_without_cli     # copy hook into a sandbox dir with no ../../../scripts → no output, exit 0
test_hook_wraps_check_line       # sandbox tree hooks/ + scripts/agent-settings stub printing "settings drift: 1 unreviewed (claude 1). Run: make settings-review" → stdout parses, .systemMessage equals that line
test_hook_silent_when_check_quiet # stub prints nothing → no output, exit 0
```

- [ ] **Step 2: Run to verify failure**

Run: `./test/test_agent_settings.sh`
Expected: hook tests FAIL.

- [ ] **Step 3: Implement the hook, add the part, regenerate the tracked file**

Run: `./scripts/agent-settings compile --no-local claude > home/.claude/settings.json && git add home/.claude/settings.json`

- [ ] **Step 4: Verify everything**

Run: `make preflight`
Expected: exit 0. `check-settings-parts` passes, and all suites, including the new one, pass.

- [ ] **Step 5: Commit**

```bash
git add home/.claude/hooks/settings-drift.sh settings.d/claude/60-settings-drift.json home/.claude/settings.json test/test_agent_settings.sh
git commit -m "Remind at session start when agent settings drift goes unreviewed"
```
