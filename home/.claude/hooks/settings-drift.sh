#!/usr/bin/env bash
# SessionStart hook: surfaces the agent-settings drift reminder to the user.
# Plain SessionStart stdout reaches only the model, so the line goes out as
# JSON `systemMessage`, which Claude Code shows to the user.
#
# Silent on every failure: a downstream box may run this hook before it has
# pulled scripts/agent-settings, and a reminder must never block a session.
set -u

cat >/dev/null

# Resolve symlinks: ~/.claude/hooks is a link back into the repo, and the CLI
# sits at the repo root, not under $HOME.
self=$(readlink -f "$0" 2>/dev/null) || exit 0
cli="$(dirname "$self")/../../../scripts/agent-settings"
[[ -x "$cli" ]] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

line=$("$cli" check 2>/dev/null) || exit 0
[[ -n "$line" ]] || exit 0

jq -n --arg m "$line" '{systemMessage: $m}' 2>/dev/null
exit 0
