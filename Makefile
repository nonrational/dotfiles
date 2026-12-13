SHELL := /bin/bash
EDITORCONFIG_CHECKER ?= editorconfig-checker

# Every target is a command, not a file (and `test/` is a directory), so rebuild unconditionally instead of maintaining a .PHONY list.
MAKEFLAGS += -B

default:
	@echo "Cowardly refusing to run on $(shell uname). Use platform specific targets."

BREW ?= /opt/homebrew/bin/brew
BREW_BASH ?= /opt/homebrew/bin/bash
SHELLS_FILE ?= /etc/shells

brew-install:
	@if [ -x "$(BREW)" ]; then \
		echo "brew already installed at $(BREW)"; \
	else \
		/bin/bash -c "$$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; \
	fi

# Make the brew bash the login shell. Replaces the README's inline block;
# safe to re-run, and the only step of setup.sh that needs sudo without a
# defaults write behind it.
set-shell:
	@[ -x "$(BREW_BASH)" ] || { echo "error: $(BREW_BASH) missing; run make brew-bundle first" >&2; exit 1; }
	@grep -qx "$(BREW_BASH)" "$(SHELLS_FILE)" || echo "$(BREW_BASH)" | sudo tee -a "$(SHELLS_FILE)" >/dev/null
	@if [ "$$(dscl . -read ~ UserShell | awk '{print $$2}')" = "$(BREW_BASH)" ]; then \
		echo "login shell already $(BREW_BASH)"; \
	else \
		chsh -s "$(BREW_BASH)"; \
	fi

# setup.sh is the one entry point for a new or existing machine; `make setup`
# is the alias, ARGS passes flags through (make setup ARGS=--dry-run).
setup:
	./setup.sh $(ARGS)

brew-bundle:
	/opt/homebrew/bin/brew shellenv > /tmp/brew-shell.env
	source /tmp/brew-shell.env && which brew && brew update && brew bundle

macos-doctor:
	@./scripts/macos-defaults.sh doctor

macos-audit:
	@./scripts/macos-defaults.sh audit

macos-apply:
	./scripts/macos-defaults.sh apply

macos-accept:
	./scripts/macos-defaults.sh accept

check-macos-defaults:
	@./scripts/macos-defaults.sh check

# nonration.al is GitHub Pages built from site/ plus the root setup.sh, so the
# served script is always main's. The pages workflow and check-site share this.
SITE_DIR ?= _site
site:
	@rm -rf "$(SITE_DIR)" && mkdir -p "$(SITE_DIR)"
	@cp site/index.html setup.sh "$(SITE_DIR)/"

check-site:
	@d="$$(mktemp -d)" && $(MAKE) -s site SITE_DIR="$$d" \
		&& cmp -s "$$d/setup.sh" setup.sh \
		&& grep -qF 'curl -sS https://nonration.al/setup.sh | bash' "$$d/index.html" \
		|| { echo "check-site: built site is missing setup.sh or the curl line" >&2; rm -rf "$$d"; exit 1; }; \
		rm -rf "$$d"

macos: macos-doctor macos-apply
	./scripts/macos-bootstrap.sh
	osascript -e 'tell app "loginwindow" to «event aevtrrst»'

# One command for a new exe.dev VM as an @nonreagent host; see the script.
exe-box:
	@test -n "$(NAME)" || { echo "usage: make exe-box NAME=<name>"; exit 1; }
	./scripts/new-exe-box.sh "$(NAME)"

macos-reset-dock:
	defaults write com.apple.dock persistent-apps -array
	killall Dock

# home/.agents/rules are mirrored by per-file symlinks in
# home/.copilot/instructions — renames in home/.agents/rules break the copilot
# links silently, so fail fast on any dangling tracked symlink.
check-symlinks:
	@broken=$$(git ls-files -z | while IFS= read -r -d '' f; do \
		[ -L "$$f" ] && [ ! -e "$$f" ] && echo "$$f"; \
	done; true); \
	if [ -n "$$broken" ]; then \
		echo "[error] broken symlinks:"; \
		echo "$$broken" | sed 's/^/  /'; \
		exit 1; \
	fi
	@echo "all tracked symlinks resolve"

# home/.agents/skills symlinks point into the mattpocock-skills submodule; an
# upstream rename or removal (e.g. 968c3be) leaves them dangling silently
# until someone happens to invoke that skill. Scoped separately from
# check-symlinks so it's safe to run in CI: check-symlinks also covers
# bin.Darwin/* app paths and every other submodule, which only resolve on a
# machine with those apps installed and submodules fetched.
check-skills:
	@broken=$$(git ls-files -z -- home/.agents/skills | while IFS= read -r -d '' f; do \
		[ -L "$$f" ] && [ ! -e "$$f" ] && echo "$$f"; \
	done; true); \
	if [ -n "$$broken" ]; then \
		echo "[error] broken skill symlinks:"; \
		echo "$$broken" | sed 's/^/  /'; \
		exit 1; \
	fi
	@echo "all skill symlinks resolve"

check-skill-frontmatter:
	@python3 scripts/check-skill-frontmatter.py

check-editorconfig:
	@if ! command -v "$(EDITORCONFIG_CHECKER)" >/dev/null 2>&1; then \
		echo "editorconfig-checker is required to check .editorconfig compliance." >&2; \
		echo "Install it with: brew install editorconfig-checker" >&2; \
		exit 1; \
	fi
	@$(EDITORCONFIG_CHECKER) -no-color

# Run the full test suite: deploy.sh behavior + shell rc smoke tests.
test:
	./test/test_deploy.sh
	./test/test_shell.sh
	./test/test_clipboard_bridge.sh
	./test/test_tmux.sh
	./test/test_kitty.sh
	./test/test_fish.sh
	./test/test_macos_defaults.sh
	./test/test_setup.sh
	./test/test_agent_settings.sh
	./test/test_exe_box.sh

deploy:
	./deploy.sh apply
	@$(MAKE) skip-mutable-settings
	./scripts/agent-settings reconcile

# Reconcile compiled agent settings into the live files without a symlink deploy.
reconcile-settings:
	./scripts/agent-settings reconcile

# List machine-side drift from the compiled settings, one item per line; then
# resolve each with: scripts/agent-settings adopt|keep|drop <tool> <id>.
settings-review:
	./scripts/agent-settings review

# Antigravity writes workspace trust state into its tracked settings.json
# through the ~/.gemini symlink, so private repo paths accumulate in a file
# this public repo tracks — committing them would name private repos here.
# skip-worktree keeps that churn out of git status and out of commits; the
# flag is per-clone, so deploy re-applies it. To commit a deliberate settings
# edit: make unskip-mutable-settings, stage everything EXCEPT the
# trustedWorkspaces key, commit, then make skip-mutable-settings again.
skip-mutable-settings:
	@git update-index --skip-worktree home/.gemini/antigravity-cli/settings.json
	@echo "skip-worktree set on antigravity settings.json"

unskip-mutable-settings:
	@git update-index --no-skip-worktree home/.gemini/antigravity-cli/settings.json
	@echo "skip-worktree cleared on antigravity settings.json"

# Ensures home/.copilot/instructions/*.instructions.md (per-file symlinks
# required by the Copilot CLI's *.instructions.md filename suffix) mirror
# home/.agents/rules/*.md 1:1 — both historical breaks (f820754, 0d4743e) were
# renames in .agents/rules/ (pre-move) that silently dangled or orphaned
# these links.
check-copilot-instructions:
	@cd home && \
	mkdir -p .copilot/instructions; \
	changed=0; \
	for rule in .agents/rules/*.md; do \
		[ -f "$$rule" ] || continue; \
		name=$$(basename "$$rule" .md); \
		link=".copilot/instructions/$$name.instructions.md"; \
		if [ ! -L "$$link" ] || [ "$$(realpath "$$link" 2>/dev/null)" != "$$(realpath "$$rule")" ]; then \
			echo "[fix] symlinking $$link -> $$rule"; \
			rm -f "$$link"; \
			ln -s "../../$$rule" "$$link"; \
			changed=1; \
		fi; \
	done; \
	for link in .copilot/instructions/*.instructions.md; do \
		[ -L "$$link" ] || continue; \
		rule=".agents/rules/$$(basename "$$link" .instructions.md).md"; \
		if [ ! -f "$$rule" ]; then \
			echo "[fix] removing orphaned symlink $$link"; \
			rm -f "$$link"; \
			changed=1; \
		fi; \
	done; \
	if [ "$$changed" -eq 1 ]; then \
		if [ -n "$$CI" ]; then \
			echo "[error] copilot instructions were out of sync. failing CI."; \
			exit 1; \
		else \
			echo "copilot instructions were updated. please commit the changes."; \
		fi; \
	else \
		echo "copilot instructions mirror home/.agents/rules"; \
	fi

# Reads the index, not the worktree file: a settings.json edit staged without
# its part (or the reverse) must fail before it is committed.
check-settings-parts:
	@unset AGENT_SETTINGS_PATH AGENT_SETTINGS_BASE; rc=0; \
	for pair in claude:home/.claude/settings.json agy:home/.gemini/antigravity-cli/settings.json; do \
		tool=$${pair%%:*}; path=$${pair#*:}; \
		if ! diff <(./scripts/agent-settings compile --no-local $$tool | jq -S .) <(git show :$$path | jq -S .); then \
			echo "check-settings-parts: $$path differs from settings.d/$$tool; edit the part, then for claude copy ./scripts/agent-settings compile --no-local claude into $$path; for agy use the make unskip-mutable-settings steps in CLAUDE.md (the live Antigravity file is untracked state until piece 2)" >&2; rc=1; \
		fi; \
	done; \
	if [ $$rc -eq 0 ]; then echo "settings.json files match their settings.d parts"; fi; \
	exit $$rc

# The one definition of "safe to commit" -- CI runs this same target, so a
# new check-* target is covered by both the moment it's added here.
preflight: test check-symlinks check-skills check-skill-frontmatter check-editorconfig check-copilot-instructions check-macos-defaults check-settings-parts check-site eval-validate eval-test

# Skill eval suite (evals/). eval-validate and eval-test are offline and free,
# and run in preflight. eval and eval-compare spend subscription usage: a
# headless claude session per case plus one per judged assert.
evals/node_modules: evals/package.json evals/package-lock.json
	cd evals && npm ci

eval-validate: evals/node_modules
	cd evals && node bin/validate.mjs

eval-test: evals/node_modules
	cd evals && npm test

# promptfoo exits 100 on any failed test; let soft failures (judged rule, detection)
# through so check-gate.mjs -- not promptfoo's exit code -- decides pass/fail.
eval: evals/node_modules
	@test -n "$(SKILL)" || { echo "usage: make eval SKILL=<skill-name>"; exit 1; }
	cd evals && mkdir -p results && EVAL_SKILL=$(SKILL) PROMPTFOO_FAILED_TEST_EXIT_CODE=0 npx promptfoo eval --no-cache -o results/latest.json
	cd evals && node bin/check-gate.mjs results/latest.json

# Free authoring loop against a local Ollama model. Bare sessions with the skill in
# the system prompt: checks that prompts render, graders parse and keys are sane,
# not how the skill loads. Sonnet (make eval) stays the reference run.
EVAL_LOCAL_URL ?= http://localhost:11434
EVAL_LOCAL_MODEL ?= gemma4:latest
eval-local: evals/node_modules
	@test -n "$(SKILL)" || { echo "usage: make eval-local SKILL=<skill-name>"; exit 1; }
	@curl -sf -m 5 "$(EVAL_LOCAL_URL)/api/version" >/dev/null || { echo "no Ollama at $(EVAL_LOCAL_URL); start it with 'ollama serve'"; exit 1; }
	cd evals && mkdir -p results && EVAL_LOCAL=1 ANTHROPIC_BASE_URL=$(EVAL_LOCAL_URL) ANTHROPIC_AUTH_TOKEN=ollama EVAL_MODEL=$(EVAL_LOCAL_MODEL) EVAL_JUDGE_MODEL=$(EVAL_LOCAL_MODEL) EVAL_SKILL=$(SKILL) PROMPTFOO_FAILED_TEST_EXIT_CODE=0 npx promptfoo eval --no-cache -j 1 -o results/local.json
	cd evals && node bin/check-gate.mjs results/local.json

eval-compare: evals/node_modules
	@test -n "$(SKILL)" || { echo "usage: make eval-compare SKILL=<skill-name>"; exit 1; }
	cd evals && EVAL_SKILL=$(SKILL) npx promptfoo eval --no-cache -c promptfooconfig.compare.yaml

link-karabiner:
	# don't link entire .config directory because it may contain secrets
	@mkdir -p $$HOME/.config
	@if [ "$$(readlink $$HOME/.config/karabiner 2>/dev/null)" = "$$PWD/karabiner" ]; then \
		echo "karabiner already linked"; \
	elif [ -e $$HOME/.config/karabiner ] && [ ! -L $$HOME/.config/karabiner ]; then \
		echo "error: $$HOME/.config/karabiner exists and is not a symlink; move it aside" >&2; exit 1; \
	else \
		ln -sfn $$PWD/karabiner $$HOME/.config/karabiner; \
	fi

link-sublime:
	@[ -d $$HOME/.sublime3/.git ] || git clone https://github.com/nonrational/sublime3 $$HOME/.sublime3
	@if [ "$$(readlink "$$HOME/Library/Application Support/Sublime Text" 2>/dev/null)" = "$$HOME/.sublime3" ]; then \
		echo "Sublime Text already linked"; \
	elif [ -e "$$HOME/Library/Application Support/Sublime Text" ] && [ ! -L "$$HOME/Library/Application Support/Sublime Text" ]; then \
		echo "error: $$HOME/Library/Application Support/Sublime Text exists and is not a symlink; move it aside" >&2; exit 1; \
	else \
		ln -sfn $$HOME/.sublime3 "$$HOME/Library/Application Support/Sublime Text"; \
	fi

# (Re)load the clipboard bridge launch agent: a socket-activated responder on
# 127.0.0.1:2224 that hands the pasteboard image to exe.dev VMs (see
# home/bin.Darwin/clipboard-bridge). deploy symlinks the plist, but launchd
# only reads it at bootstrap: run this once after deploy and again after edits.
clipboard-bridge:
	-launchctl bootout gui/$$(id -u)/org.nonrational.clipboard-bridge 2>/dev/null
	launchctl bootstrap gui/$$(id -u) $$HOME/Library/LaunchAgents/org.nonrational.clipboard-bridge.plist
	@launchctl list | grep -q org.nonrational.clipboard-bridge && echo "org.nonrational.clipboard-bridge loaded; it spawns on connect to 127.0.0.1:2224"

backup-preferences:
	cp $$HOME/Library/Preferences/com.googlecode.iterm2.plist $$PWD/etc/com.googlecode.iterm2.plist
	cp $$HOME/Library/Containers/com.if.Amphetamine/Data/Library/Preferences/com.if.Amphetamine.plist $$PWD/etc/com.if.Amphetamine.plist
	defaults export com.manytricks.Moom $$PWD/etc/com.manytricks.Moom.plist

restore-preferences:
	@mkdir -p $$HOME/Library/Preferences/
	cp $$PWD/etc/com.googlecode.iterm2.plist $$HOME/Library/Preferences/com.googlecode.iterm2.plist
	@mkdir -p $$HOME/Library/Containers/com.if.Amphetamine/Data/Library/Preferences/
	cp $$PWD/etc/com.if.Amphetamine.plist $$HOME/Library/Containers/com.if.Amphetamine/Data/Library/Preferences/com.if.Amphetamine.plist
	defaults import com.manytricks.Moom $$PWD/etc/com.manytricks.Moom.plist

macos-disable-restore-apps-on-login:
	# See https://apple.stackexchange.com/a/322787
	# clear the file if it isn't empty (lifting the flag a previous run set)
	find ~/Library/Preferences/ByHost/ -name 'com.apple.loginwindow*' -exec chflags nouimmutable {} \;
	find ~/Library/Preferences/ByHost/ -name 'com.apple.loginwindow*' ! -size 0 -exec tee {} \; < /dev/null
	# set the user immutable flag
	find ~/Library/Preferences/ByHost/ -name 'com.apple.loginwindow*' -exec chflags uimmutable {} \;

set-file-associations:
	./scripts/set-file-associations.sh

init-submodules:
	git submodule update --init --recursive
