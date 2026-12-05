# Contributing

Thanks for your interest in direct.nvim. Keep each branch and pull request to
one task, and write a failing test before implementing a behavior change. Run
the relevant test first to confirm it fails for the expected reason, then run
the full checks before submitting.

Add every user-visible change to the `Unreleased` section of
[`CHANGELOG.md`](CHANGELOG.md). When behavior, options, or mappings change,
keep [`README.md`](README.md) and the Neovim help (`doc/direct.txt`) in sync.
Before a release, every merged pull request since the last tag needs a changelog
entry.

## Development

On macOS, install the prerequisites with [Homebrew](https://brew.sh/):

```sh
brew install neovim git                    # tests and coverage
brew install asciinema agg expect          # demo recording
brew install imagemagick                   # social preview image
brew install --cask font-jetbrains-mono-nerd-font
```

The font is only needed for the demo GIF, which renders the file icons with it.

The tests run in Neovim's embedded Lua and need only Neovim 0.11.7 or later:

```sh
make lint
make test
```

`make lint` checks Lua with Luacheck and StyLua, then checks source errors with
LuaLS. Install those three tools locally if you want to run the same quality
checks as CI.

The real-process end-to-end check also requires Python 3.9 or later:

```sh
make e2e                 # override Python with PYTHON=python if needed
```

`tests/` holds only the suite: `*_spec.lua` files in a folder named after the
area they test, the `run.lua` runner, helpers in `tests/support/`, fixtures in
`tests/fixtures/`, the real-process checks in `tests/e2e/`, and the startup
smoke check `live_startup.sh`. Tooling that is not a test lives in `scripts/`:
the Neovim version check, and the coverage pipeline and its baseline in
`scripts/coverage/`.

For coverage, `make coverage` fetches
[LuaCov](https://github.com/lunarmodules/luacov) with Git into the ignored
`.rocks/` directory, then runs the suite with it:

```sh
make coverage          # enforces policy and writes coverage/summary.md
make coverage-check    # requires a PASS marker in coverage/summary.md
make coverage-summary  # prints the Markdown summary
```

On pull requests and pushes to `master`, CI runs the suite with coverage on
Linux against Neovim 0.11.7 and on Linux, macOS and Windows against latest
stable Neovim, rejects coverage below the floor, checks the full Lua tree with
Luacheck, StyLua and LuaLS, tests nightly Neovim on Linux, and checks
the demo tour and real-process end-to-end scenarios.

`make ci` runs linting, coverage, startup checks, and end-to-end tests locally.

## Release checklist

1. Add user-visible changes to the `Unreleased` section of
   [`CHANGELOG.md`](CHANGELOG.md) and keep the README and help docs in sync.
   Before release, check that every merged pull request since the last tag has
   a changelog entry.
   Release PRs may edit a released section and should use the `release` label
   to skip the CI check that protects published release notes.
   Remove features that the release ships from the "arrives in the next
   release" note under Installation in the README.
2. Merge the release PR, then create and push an annotated `vX.Y.Z` tag on the
   resulting `master` commit.
3. Publish a GitHub release for that tag using the matching changelog section.

Version tags are the versions installed by lazy.nvim's `version = '*'`.

## Demo recording

`make demo` records a scripted tour of direct.nvim with
[asciinema](https://asciinema.org/) and converts it to `demo/tour.gif` with
[agg](https://github.com/asciinema/agg). The tour uses a throwaway Git
repository and data directory. `make demo-check` plays the same tour without
recording it and checks the result. See [`demo/README.md`](demo/README.md) for
details.

`make social-preview` renders `demo/social-preview.svg`, with a frame of the
tour GIF, into `demo/social-preview.png` (the image GitHub shows when the
repository is linked) and `demo/readme-banner.png` (the README's banner). It
needs ImageMagick 7. Re-run it after re-recording the tour, and upload the new
image in the repository's **Settings → General → Social preview**; GitHub
doesn't read it from the repo.

## Persisted data formats

Treat files written by direct.nvim as user data. When changing a persisted
format, bump its existing version marker and add a new immutable fixture
directory under `tests/fixtures/formats/<version>/`. Do not edit or regenerate
fixtures for an older release; add a new directory for each release baseline.
Tests must show that older data is either read with the same meaning or refused
without changing its bytes or allowing the requested operation to proceed.

Some persisted artifacts are not versioned formats. Do not invent a marker
retroactively in a historical fixture: document the limitation, and introduce
a marker only as part of a deliberate format change. For v0.3.0, the register
golden is its one-line pointer and copied-entry tree rather than a manifest,
and the lock golden is the empty advisory-lock file; neither had a version
marker or manifest at that release.
