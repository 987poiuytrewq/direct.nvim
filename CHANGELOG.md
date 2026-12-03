# Changelog

Notable changes to direct.nvim are documented here. Versions follow
[Semantic Versioning](https://semver.org/); release tags use the `v` prefix.

## [Unreleased]

## [0.5.0] - 2026-12-03

> **Beta:** The maintainer pre-release soak was not performed. Please share
> what worked and what did not in [issue #159](https://github.com/987poiuytrewq/direct.nvim/issues/159).

### Added

- Add the opt-in `map_mouse_keys` option for Direct's folder-icon and
  double-click handlers, leaving tabline mouse clicks available to plugins by
  default.
- Show active, overridden Direct listing mappings in a floating help window with
  `g?`; disabled mappings are omitted.
- Configure name, natural, or comparator-based listing order and custom hidden
  entry rules while keeping Git-ignore and `wildignore` filtering independent.
- Add `:DirectPlan`, a read-only floating preview of the filesystem actions a
  save would apply, or the refusal that would stop it. It has no default key;
  set `mappings.plan` to add one.
- Choose where file icons come from with `icons.provider`: mini.icons,
  nvim-web-devicons, a custom function, or none, detected automatically by
  default. Set `color_file_icons = false` to keep the glyphs without their
  colours.
- Map a key in `mappings` directly to a Lua function, and read the entries
  under the cursor or Visual selection with `current_entry()` and
  `selected_entries()`. The help has copy-path and open-terminal recipes.
- Show a header naming the active view in the Git-status (`gs`) and Git-diff
  (`gd`) views, with the compared ref for `gd`.

### Changed

- Rename the project to direct.nvim. The old direct.vim GitHub URLs redirect,
  and `require('direct')`, the commands, the help tags and your data are
  unchanged.
- Reorganise the README for new users: lead with filesystem undo and safety,
  add a no-install trial, a guide for oil.nvim users and badges, and collapse
  reference sections.
- Report all invalid options from one `setup()` call together in a single error
  notification.
- Give save preflight refusals stable `E-DIRECT-*` codes, plain-language fixes,
  and row diagnostics when the offending listing row is known. Document every
  refusal and intentional expanded-tree save limitation in
  `:help direct-refusals`; partial action failures remain distinct.
- Show deleted files in Git views with their filetype icon.
- List large directories faster: skip a redundant stat for unchanged rows when
  re-listing, and stop checking whether a folder collapses as soon as it has a
  second visible entry.

### Fixed

- Keep folder-icon clicks working when Neovim reports virtual-text cursor
  columns differently across versions.
- Keep a grouped rename permutation with the other recorded actions from the
  same sync, so one undo reverses the permutation and its companion operations.
- Delete an entry that frees a destination before the grouped renames and
  moves that need it, so rotations combined with moves and deletes save
  correctly.
- Keep Git colours and symbols in place while Git status refreshes, instead of
  flashing off and back on.
- Keep listings usable when a Git-ignore query fails, showing entries
  unfiltered, and verify the ignore rules again before a save changes anything.
- Highlight entries in the Git-diff view.
- Show the Git-status and Git-diff view header in full when line numbers or a
  sign column are on.

## [0.4.0] - 2026-11-18

> **Beta:** The maintainer pre-release soak was not performed. Please share
> what worked and what did not in [issue #159](https://github.com/987poiuytrewq/direct.vim/issues/159).

### Changed

- Keep `:DirectSync` asynchronous while making `:write` wait for the filesystem
  and history commit; `<C-c>` stops waiting without canceling the save. Queue
  `:wa` saves and wait on pending saves before quit.
- Limit each undo/redo stack to 1000 steps by default; set `history_limit` to
  another positive value to change the cap. Remove trash older than 90 days by
  default; set `trash_retention = false` to disable automatic cleanup, or
  configure `max_age_days` and `max_size_bytes`.
- Store the history lock at `<data>/direct/.direct-history.lock`, with a
  companion `.owner` file for the holder PID. The old `<data>/.direct-history.lock`
  location is left untouched and is harmless once older versions stop running.
- Bound Git ref completion waits to 200 ms, cache refs briefly, and cap directory
  completion candidates.
- Keep deleted entries in trash and point the register at them instead of
  copying them; explicit yanks now copy in the background under the pending
  operation guard.
- Remove unreferenced old register copies and report history counts and register
  size in `:checkhealth`.
- Retry busy history locks for up to two seconds with a clear message and holder
  PID when available. Release the lock while paste prompts wait and explicit
  yanks copy, then recheck the register, history and destination before resuming.
- Retry contended history locks asynchronously for saves, undo/redo, yank, and
  paste; synchronous waits guard against re-entrant operations and clean up if
  interrupted.
- When history drops steps, apply age retention to their trash paths without
  rescanning the whole trash; skip register pruning while paste references are
  unchanged.
- Delete collapsed directory chains as one undoable action while keeping parents
  that still contain hidden or otherwise unlisted entries.
- Treat unambiguous top-level whole-line file and directory replacements as
  renames, preserving their contents.
- Use the configured directory separator between collapsed path components.
- Explain unsupported safe no-replace renames and report the data-directory
  capability in `:checkhealth`.

## [0.3.0] - 2026-11-16

### Changed

- Use `git.ignore_timeout_ms` for Git-ignore queries, including sync-time retries
  after a timed-out listing, instead of `git.timeout_ms`. If you raised
  `git.timeout_ms` to accommodate a slow repository, raise
  `git.ignore_timeout_ms` as well.
- Collapse chains of single-child directories into one row, such as
  `src/main/java/`, by default. Set `collapse_single_entry_directories = false`
  to keep one row per directory.

- Remove the legacy positional sync classifier; duplicate-row detection now
  happens in the identity-based sync plan.
- Correct the CI description, remove an unused LuaRocks rockspec, and point the
  historical Git-ignore benchmark to the current comparison.
- Run StyLua over all Lua modules, require zero Luacheck warnings, and expand
  LuaLS checking to the full module tree with `undefined-field` diagnostics on.
- Document that the default `gd`, `<leader>gr`, and `<leader>gu` mappings can
  shadow LSP or Git plugin keys inside Direct listings, with per-action examples
  for remapping them.
- Mark `:DirectGitRestore` backups in the trash view and offer a confirmed
  put-back that preserves the current file in trash as an undoable step.
- Make trash restore completion list IDs without sizing entries or recovering
  metadata; mark filesystem-estimated deletion dates in the trash view.

### Fixed

- Preserve changed worktree contents in trash before `:DirectGitRestore`; report
  backup IDs and original paths for manual recovery.
- Limit automatic trash retention to one full scan per data directory per
  Neovim session; `:DirectTrash` still forces a fresh pass.

### Added

- Add `git.ignore_timeout_ms` to set the Git-ignore query deadline (default
  `200` ms).
- Add `:DirectToggleDirectoryCollapse`, mapped to `gC`, to switch directory
  collapsing for the current listing.
- Let `DirectSyncPre` cancel a save, and emit post events for trash operations,
  history reset and Git worktree restore.
- Add `:DirectTrash` completion for subcommands and IDs, plus confirmed restore
  and close mappings in the trash view.
- Recover original paths and entry types from history, with an estimated
  deletion time, when listing older trash entries without metadata. These
  entries can then be restored normally and considered for age-based retention.

## [0.2.1] - 2026-11-11

### Changed

- Make `:DirectGitStatus` and `:DirectGitDiff` use the current listing when run
  from one without `--dir`; add completion for their options, refs and dirs.
- Make `buffers.reuse = false` listings show their directory path, clean up
  clean buffers during navigation, and offer to switch to an existing modified
  listing for the same directory.

### Fixed

- Allow saves to proceed after unrelated external entries are added, removed or
  replaced at the root and in expanded directories, while preserving conflicts
  on edited sources and requested destinations. Clarify recovery after text undo
  loses a row identity.
- Keep forced trash restore/empty from stranding undo history: confirm and drop
  the affected records and earlier overlapping steps that depend on them. When
  a missing source makes undo/redo fail, explain how to drop that stack entry.
  Link paste/unpaste records to each created destination, including pasted
  directories, so deleting a pasted entry cannot leave its creator undoable.
- Preserve other windows showing a Direct listing when opening a file or
  navigating directories removes the source buffer.

### Added

- Add `:DirectHistory drop [undo|redo]` to remove one irrecoverable top step,
  with completion for the command and stack direction.

## [0.2.0] - 2026-11-11

### Fixed

- Avoid replacing the global `vim.fn.confirm` while applying LSP workspace edits.
- Refuse `p`, `P`, `:DirectPaste` without a directory, and `:DirectPasteAs` in
  a modified listing, preserving unsaved edits.
- Bound Git-ignore queries by `git.timeout_ms`; on timeout, keep the listing
  available without filtering, retry before save, and refuse edits to paths that
  would be hidden. Mark timed-out listings and let `gi` disable the filter
  without losing edits. Prune ignored/untracked subtrees during nested-repository
  discovery and cache unchanged snapshots.

### Added

- Add directory-targeted `:DirectGitStatus` and `:DirectGitDiff` commands; the
  latter can include staged, unstaged, and non-ignored untracked paths.
- Add `:DirectGitDiff` filtering for committed changes from a branch's merge
  base to `HEAD`, toggled in the current listing with `gd`.
- Add collapsed single-child directory chains, configurable buffer reuse and
  open placement, and support for Neovim 0.11.7.

### Changed

- Remove LuaRocks packaging; install the plugin through Git-based plugin
  managers or GitHub releases.

## [0.1.0] - 2026-11-09

Initial tagged release.

### Changed

- Replaced the conflicting `gc` / `gr` Git mappings with `<leader>gr` for
  confirmed worktree restore and `<leader>gu` for unstage.
- Git worktree restore names the path and affected tracked-file count before
  discarding changes.

### Included

- Edit directory listings to create, delete, rename, move, undo, and redo
  filesystem entries.
- Expand directories in place; combine root and expanded-tree changes in one
  save, with persistent JSONL history and recovery safeguards.
- Add asynchronous sync and cross-filesystem copy progress, Git status and
  actions, LSP file-operation notifications, trash management, and health
  diagnostics.
- Add per-action mappings, `<Plug>` actions, split/tab opens, user events, and
  a read-only filesystem history view.
