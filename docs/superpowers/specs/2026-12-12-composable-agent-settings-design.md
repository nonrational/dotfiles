# Composable agent settings

**Issue:** #26 \
**Date:** 2026-12-12 \
**Status:** design; goals, approach, and machine-owned keys approved 2026-12-12

## Intent

Agent config files (Claude Code's `settings.json`, Antigravity's `settings.json`, Codex's `hooks.json`) become build outputs compiled from parts, rather than single tracked files that tools rewrite in place. Two needs drive this:

1. **Composability.** Different boxes need different config. Moshi's hooks belong on @nonreagent's exe.dev boxes, committed in the `nonreagent/dotfiles` fork, and never on the human's Mac. Today the fork's `build.sh` rebuilds `settings.json` from upstream on every build, so anything an installer adds is wiped, and `overlay/append` concatenates text, which breaks JSON. A future box type should add its own parts without editing anyone else's.
2. **Churn and privacy.** Tools rewrite their settings files with machine-local values: Claude Code adds `modelSettings`, `voice`, `voiceEnabled` and reorders keys; Antigravity appends private workspace paths to `trustedWorkspaces`. Today `home/.gemini/antigravity-cli/settings.json` hides that behind `skip-worktree` (which also hides real edits), and Claude's file shows dirty after routine use.

The human wants new tool-written settings ignored until they choose to review them, never shown as dirty in git, and a periodic reminder to review so worthwhile changes (e.g. `voice` with tap mode) get adopted rather than lost.

## Goals

1. Claude's `settings.json`, Antigravity's `settings.json`, and Codex's `hooks.json` are compiled from parts. Each part belongs to the repo and profile that needs it.
2. Profiles by repo: shared parts live in this repo; @nonreagent's exe-box parts (moshi) live in the fork and never reach the Mac. A new box type adds parts without editing others'.
3. `scripts/new-exe-box.sh` produces a box with moshi's hooks installed, through the fork's existing `install.sh`, with no extra step.
4. Tool rewrites never show as dirty in git.
5. Nothing private reaches a commit: machine-local values live only in files git never tracks.
6. Drift stays visible on the human's schedule: a review command lists what the machine changed, and a weekly reminder at session start nudges a review. Adopting, keeping local, or dropping each item takes one step.
7. Retire `skip-worktree` and the `skip-mutable-settings` / `unskip-mutable-settings` dance.

## Non-goals

- Codex `config.toml`, and TOML merging generally. Named gap until a part needs it.
- Changing third-party installers. Moshi keeps writing where it writes; we capture its output.
- Claude Code's native plugin hooks (`hooks/hooks.json` in a plugin). One mechanism for all three tools.
- Copy or generate behavior in `deploy.sh`. It stays symlink-only, per `2026-07-06-manifest-deploy-spike-design.md`. Compiling is a separate tool.
- Moshi pairing or any moshi config beyond its hooks. The pairing token stays manual.
- Auto-adopting drift. Nothing moves from a live file into a part without the human choosing it.

## Anti-goals

Any of these is a failure even if the rest works:

- A missed step on some box silently leaves Claude without its hooks or statusline.
- The reminder nags every session, or about items already chosen as keep-local.
- The fork's build breaks on an upstream change it hasn't adapted to yet. The fork builds from upstream `main` HEAD, so upstream must never land a state the current fork can't build.

## Approaches considered

| Approach | Trade-off | Verdict |
|---|---|---|
| **A. Git clean filter** (`.gitattributes` + jq strips local keys on staging; smudge restores them from a stash in `.git/`) | Spiked on 2026-12-12 (findings on issue #26). Never leaks, survives torn writes, keeps live file in place. But git's size check shows a phantom ` M` with an empty diff after every tool rewrite, and plain `git pull` aborts on it. Fails open on an unconfigured clone. The fork already runs a variant (`strip-model`). | Rejected: cannot give a clean worktree, and doesn't compose. |
| **B. Compile from parts + reconcile the live file** (this design) | Live file leaves git entirely, so it can't be dirty or leak. Parts give composability. Costs: a compile/reconcile step must run on every box, and pulled changes wait for it. | **Picked.** |
| **C. Claude plugin hooks as `hooks.d/`** | Native, no merge for our own hooks. Covers Claude hooks only: no Antigravity/Codex, no non-hook keys, and moshi still writes into `settings.json`. | Rejected: partial. |
| **D. Keep skip-worktree, extend to Claude** | Zero work. Hides real edits and drift, which is the problem. | Rejected. |

## Design

### Vocabulary

- **Tool**: one of `claude`, `agy` (Antigravity), `codex`. Each has one **live path**: `~/.claude/settings.json`, `~/.gemini/antigravity-cli/settings.json`, `~/.codex/hooks.json`.
- **Part**: a JSON file holding a fragment of one tool's config, e.g. `settings.d/claude/40-tmux-bell.json`.
- **Compiled**: the merge of all parts for a tool, in order.
- **Live**: the file the tool actually reads and writes. Never tracked by git.
- **Applied**: the compiled result last written into live, kept in local state for three-way reconcile.
- **Drift**: where live differs from applied: added keys and hook entries, changed values, and items removed on this machine.
- **Machine-owned key**: a top-level key the machine controls. A part may give it a starting value, but reconcile never changes it once live has it, and it is never drift.
- **Local part**: a per-machine part, outside any repo, holding items the human chose to keep on this machine only.

### Parts and merge

- Parts live in `settings.d/<tool>/*.json` at the repo root, merged in lexical filename order. A two-digit prefix orders them (`00-base.json`, `40-tmux-bell.json`). Parts are source, not deployed, so they sit outside `home/`.
- **Search path**: the `settings.d/` beside the CLI (resolved from the script's own location, overridable with `AGENT_SETTINGS_BASE`), then each directory in `AGENT_SETTINGS_PATH` (colon-separated, merged in the order listed), then the local part. The fork sets `AGENT_SETTINGS_PATH` to its own parts directory.
- **Merge rules**, applied left to right:
  - objects deep-merge;
  - scalars: later part wins;
  - arrays: concatenate, then drop exact duplicates (first occurrence kept). This covers `hooks.<event>` and `permissions.allow` alike. Removing an array element means editing the part that adds it.
- A tool with **no parts on any path** is skipped entirely: its live file is never touched. This keeps the Mac's `~/.codex/hooks.json` (written by whatever is installed there) out of scope until a part exists.

Initial parts are split from today's committed files by concern. For Claude, roughly: base settings (attribution, permissions, model, effort, theme, flags), statusline, one part per hook group (session cost, turn end, tmux bell, speak). Antigravity starts as one part from its current file minus nothing (`trustedWorkspaces` isn't committed today). Upstream ships no Codex parts.

### Machine-owned keys

Some keys change all the time through normal use, and reviewing them would make the reminder nag after every `/model`. Each tool lists them in `settings.d/<tool>/_machine-owned`, one top-level key per line. Files starting with `_` are not parts. Lists from every directory on the search path are combined, so the fork can add its own. The human chose this list on 2026-12-12:

- `claude`: `model`, `modelSettings`, `effortLevel`, `enabledPlugins`
- `agy`: `trustedWorkspaces`, `model`

Rules:

- A part may set a machine-owned key. That value is a starting default: reconcile writes it only when live lacks the key.
- Reconcile otherwise leaves machine-owned keys exactly as live has them, including when parts change their default.
- `review` and `check` never list them.
- The piece 1 equality check and `compile` include them, so the committed defaults (e.g. `model: opus`) still come from parts.

`voice` and `voiceEnabled` are deliberately not machine-owned: they surface once in review, and the human adopts them into a shared part.

Splitting hooks into per-group parts is what lets the fork drop the speak hooks by not including that part, replacing `build.sh` step 4b (pruning hook commands whose script was excluded).

### The CLI

One script, `scripts/agent-settings`, bash + jq, with subcommands:

| Command | Does |
|---|---|
| `compile <tool>` | Prints the compiled JSON. No writes. |
| `reconcile [<tool>]` | Three-way merges compiled into live (below), backing up live first. All tools with parts when no tool given. |
| `review [<tool>]` | Lists drift items, one per line, each with a stable id (a JSON path plus, for array entries, the entry). Records the review time. |
| `adopt <tool> <id> <part-file>` | Takes the machine's state into the repo: writes an added or changed item into the named part file (creating it if needed), or, for a removal, deletes the item from the part that supplies it. The human then commits. |
| `keep <tool> <id>` | Keeps the machine's state on this machine only: an addition or change goes into the local part; a removal goes into a local tombstone list that reconcile applies after compiling. Either way it stops being drift. |
| `drop <tool> <id>` | Discards the machine's state: an addition is removed from live, a change or removal is restored from compiled. |
| `check` | Exit 0 and silent when there is no drift or the last review was under 7 days ago; otherwise prints one summary line. Used by the reminder. |

`make reconcile-settings` and `make settings-review` wrap `reconcile` and `review`.

### Reconcile

Inputs: compiled `C`, applied `A` (absent on first run: treat as `C`), live `L`. If `L` is absent and a backup exists, reconcile uses the newest backup as `L` and says so; with no backup, `L` is `{}`.

1. Copy `L` to a timestamped backup.
2. Compute machine changes `M` between `A` and `L`: additions, changed values, and removals (array entries and keys in `A` that `L` lacks).
3. Write `L' = C + M`, except: where `C` changed an item relative to `A` *and* `M` also changed it, `C` wins, and reconcile prints the overwritten machine value.
4. Items in `A` but not `C` (removed from parts) are removed from `L'`, unless `M` holds them as machine additions. Machine removals stay removed until reviewed.
5. Write `L'` atomically (temp file + `mv`), then write `C` as the new `A`.

Any JSON parse failure (e.g. a torn write by the tool) aborts with no write. A tool rewriting live between read and write loses that write; the backup covers it, and this is accepted.

If live is a symlink (the fork's current layout), reconcile replaces it with a real file.

**Tracked live paths are skipped.** If the live path resolves to a file git tracks (the Mac during piece 1, where `~/.claude` points into this checkout), reconcile prints a skip line and leaves it alone. The piece 1 equality check compares `compile` with the committed blob, never with the live file.

### Local state

Under `${XDG_STATE_HOME:-~/.local/state}/agent-settings/<tool>/`: `applied.json`, `local.json` (the local part), `tombstones.json`, `reviewed-at`, and `backups/`. Nothing here is in any repo.

### Live files leave git

- `home/.claude/.gitignore`: drop `!settings.json`. `home/.gemini/.gitignore`: drop `!antigravity-cli/settings.json`. Both live files sit inside the symlinked directories on the Mac, now untracked.
- `git rm --cached` both files in the same commit that adds their parts.
- Remove `skip-mutable-settings`, `unskip-mutable-settings`, and the call in `make deploy`. Update the CLAUDE.md gotcha and the `make deploy` description.

### When reconcile runs

- Mac: `make deploy` and `setup.sh` run `reconcile` after the symlink apply.
- Exe boxes: the fork's `install.sh` runs it (piece 3).
- On demand: `make reconcile-settings`.

### Reminder

A Claude `SessionStart` hook, `home/.claude/hooks/settings-drift.sh`, runs `agent-settings check` and surfaces its line to the human when it prints one. Per the repo gotcha, it exits 0 silently if the CLI isn't present (lagging deploy). Because keep-local items compile in, they never count as drift, so they never nag.

The hook itself lives in a part, so it is compiled into live like any other hook.

## Sequencing constraints

These ordering rules exist because the fork builds from upstream `main` HEAD and the Mac's deployed checkout is the live config.

1. **Untracking `settings.json` deletes it on pull.** When a clone pulls the commit that `git rm --cached`s a live file, git deletes it from the worktree, and Claude loses its hooks until reconcile runs. The Mac must run `make deploy` immediately after that pull; say so in the PR. Machine-local keys written since the last reconcile are lost unless the human copies the live file aside before pulling; the PR's instructions say so. Everything up to the last reconcile comes back from the snapshot of what that reconcile last wrote (`last-written.json` in the state dir), not from the pre-write backup.
2. **The fork must handle upstream parts before upstream drops `settings.json`.** The fork's `allowlist` names `home/.claude/settings.json`, and `build.sh` errors on an allowlist path with no tracked files. So the order is: (a) upstream adds `settings.d/` and the CLI while still tracking `settings.json`; (b) the fork learns to build from parts and stops selecting `settings.json`; (c) upstream untracks `settings.json`. In (a), the tracked `settings.json` and the parts must compile to the same thing; a test asserts it.

## Pieces

1. **Upstream, parts + CLI** (this repo): `settings.d/` for claude and agy, `scripts/agent-settings`, reconcile wired into `make deploy`/`setup.sh`, reminder hook, tests. `settings.json` stays tracked; a check asserts it equals `compile claude`.
2. **Upstream, untrack**: gitignore the live files, retire skip-worktree, update CLAUDE.md. Lands after piece 3's fork change. `setup.sh` reaches reconcile only through `make deploy`, which runs only when `deploy.sh audit` fails, so an already-deployed machine running `./setup.sh` never reconciles; piece 2 must give reconcile its own `setup.sh` step before the live files are untracked.
**Open decision before piece 3: first-run array additions.** On the first reconcile (no `applied.json`), every live array entry not in the compiled result becomes a machine addition. A live file whose hook grouping differs structurally from the parts (for example old `Stop:[{hooks:[a,b]}]` against parts `[{hooks:[a]},{hooks:[b]}]`) therefore ends up with duplicate groups, and the hooks run twice. Piece 3 must decide how to handle this, for example by holding first-run array additions as review items instead of applying them.

3. **Fork adoption** (nonreagent/dotfiles): `build.sh` copies `scripts/agent-settings` and the chosen `settings.d/` parts straight from its upstream clone, outside the allowlist/manifest path (neither is placed by `manifest`, and `deploy.sh` must not symlink them), keeping them side by side so the CLI finds its parts by its own location; it selects upstream parts (minus speak) with its own list, add `overlay/settings.d/{claude,codex}/` moshi parts, set `AGENT_SETTINGS_PATH`, run reconcile in `install.sh`, retire `strip-model`, replace symlinked live files with real ones. Builds on the fork's in-flight `moshi-hook-autoupdate` branch. Moshi parts are hand-written from the hook entries its installer produces (fixed commands, e.g. `'/home/exedev/.local/bin/moshi-hook' codex-hook`); the fork stops running `moshi-hook install` for hooks. If it runs anyway, its entries equal the part's and exact dedupe absorbs them, so they are not drift. A tool counts as having parts if any directory on the search path has one, so Codex compiles from the fork's moshi part alone.

## Testing

`test/test_agent_settings.sh`, sandboxed `$HOME` like the other suites, added to `make test`:

- merge order, deep merge, array concat + dedupe;
- machine-owned keys: default written when absent, never overwritten, never listed as drift;
- reconcile: first run, machine-only key survives, repo change propagates, repo removal propagates, conflicting change (repo wins, printed), symlinked live replaced;
- torn JSON in live aborts with no write;
- tool with no parts is untouched;
- `keep` removes an item from drift; `adopt` writes the part; `drop` removes from live;
- `check` silent within 7 days and with no drift, one line otherwise;
- (piece 1) committed `settings.json` equals `compile claude`.

## Left to the builder

- Exact part boundaries and filenames.
- Drift id format, as long as it is stable across runs and copy-pasteable.
- How the `SessionStart` hook surfaces its line to the human (verify against Claude Code's hook docs).
- Backup retention.
- Whether `review` is a plain listing or offers an interactive prompt; non-interactive subcommands must exist either way.
