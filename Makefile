NVIM ?= nvim
PYTHON ?= python3
COVERAGE_PLATFORM ?= local
DEMO_FONT ?= CommitMono Nerd Font
# The README shows the GIF at exactly half its pixel size, so it stays sharp
# on Retina screens. With DEMO_FONT, 30px makes a 1368x1176 GIF: both even, so
# the README's width="684" maps each GIF pixel to exactly 2x2 screen pixels.
# Changing the font or size changes the GIF's size: update that width to half
# the new width, and keep both dimensions even.
DEMO_FONT_SIZE ?= 30
DEMO_GIF ?= demo/tour.gif
DIRECT_LISTING_SAMPLES ?= 3
DIRECT_LISTING_BUDGET_MS ?= 300
DIRECT_LISTING_GITIGNORE_BUDGET_MS ?= 750
LUACHECK ?= luacheck
LUALS ?= lua-language-server
LUALS_LOGPATH ?= $(CURDIR)/.cache/luals
.PHONY: ci test lint coverage coverage-deps coverage-check coverage-summary live-startup e2e demo demo-record demo-gif demo-check listing-benchmark check-nvim

ci:
	$(MAKE) coverage
	$(MAKE) coverage-check
	$(MAKE) coverage-summary
	$(MAKE) live-startup
	$(MAKE) e2e

test: check-nvim
	$(NVIM) --headless -l tests/run.lua

lint:
	$(LUACHECK) --no-color lua/direct plugin ftplugin tests
	stylua --check lua/direct plugin ftplugin tests
	@mkdir -p '$(LUALS_LOGPATH)'
	$(LUALS) --check=lua/direct --configpath='$(CURDIR)/.luarc.json' --checklevel=Error --logpath='$(LUALS_LOGPATH)'

coverage-deps:
	bash tests/install_coverage_deps.sh

coverage: check-nvim coverage-deps
	@mkdir -p coverage
	@rm -f coverage/luacov.stats.out coverage/summary.md
	NVIM='$(NVIM)' bash tests/run_coverage.sh

coverage-check:
	@test -s coverage/summary.md || { echo 'Run make coverage before make coverage-check' >&2; exit 1; }
	@grep -Fq '**Policy: PASS**' coverage/summary.md || { \
	  echo 'coverage policy failed or the report is incomplete; inspect coverage/summary.md' >&2; \
	  exit 1; \
	}
	@echo 'coverage policy passed in the LuaCov reporter'

coverage-summary:
	@test -s coverage/summary.md || { echo 'Run make coverage before make coverage-summary' >&2; exit 1; }
	@cat coverage/summary.md

live-startup:
	bash tests/live_startup.sh

e2e: check-nvim
	NVIM='$(NVIM)' $(PYTHON) tests/e2e/run.py
	NVIM='$(NVIM)' $(PYTHON) tests/e2e/run_a49.py

listing-benchmark: check-nvim
	DIRECT_LISTING_SAMPLES='$(DIRECT_LISTING_SAMPLES)' \
	DIRECT_LISTING_BUDGET_MS='$(DIRECT_LISTING_BUDGET_MS)' \
	DIRECT_LISTING_GITIGNORE_BUDGET_MS='$(DIRECT_LISTING_GITIGNORE_BUDGET_MS)' \
	$(NVIM) --headless -l bench/listing.lua

# The README demo: record the tour with asciinema, then convert it to a GIF
# with agg. DEMO_FONT must be a Nerd Font, so the icons render.
demo: demo-record demo-gif

demo-record: check-nvim
	NVIM='$(NVIM)' CAST_DIR='$(abspath demo/casts)' ./demo/demo.sh --force

demo-gif:
	@test -s demo/casts/tour.cast || { echo 'Run make demo-record before make demo-gif' >&2; exit 1; }
	@command -v agg >/dev/null 2>&1 || { echo 'agg is required to convert the recording (install it and ensure it is on PATH)' >&2; exit 1; }
	agg --font-family '$(DEMO_FONT)' --font-size $(DEMO_FONT_SIZE) demo/casts/tour.cast '$(DEMO_GIF)'

# Play the tour without recording it, and check its result.
demo-check: check-nvim
	NVIM='$(NVIM)' ./demo/demo.sh --check

check-nvim:
	@command -v $(NVIM) >/dev/null 2>&1 || { echo 'Neovim >= 0.11.7 is required (set NVIM=/path/to/nvim if needed)' >&2; exit 1; }
	@$(NVIM) --headless -u NONE -l tests/check_nvim.lua
