-- tests/git/git_restore_coverage_spec.lua -- backup types and refusal paths for worktree restores.
--
-- The integration spec proves the happy path against a real repository. These
-- focused tests pin the remaining contracts: every supported worktree entry
-- type is backed up, unsupported entries and metadata failures refuse before
-- Git runs, rechecks cannot be bypassed, and a failed spawn still emits the
-- post event with the failure reason.

local H = require('tests.support.harness')
local buffer = require('direct.buffer.buffer')
local events = require('direct.events')
local git_status = require('direct.git')
local git_restore = require('direct.git_restore')
local run = require('direct.run')
local trash = require('direct.trash')

local function fake_listing(root, target, record_name)
  return {
    root = root,
    get_entry_path = function() return target, target and nil or 'no selection' end,
    get_entry_record = function() return record_name and { name = record_name } or nil end,
  }
end

local function run_restore(options)
  options = options or {}
  local stubs, captured, emitted = {}, {}, {}

  local function stub(mod, name, fn) stubs[#stubs + 1] = H.stub(mod, name, fn) end

  stub(buffer, 'restore', function() return options.listing end)
  stub(buffer, 'cancel_git_status', function() end)
  stub(buffer, 'refresh_git_status', function() end)

  local status_calls = 0
  stub(git_status, 'worktree_changes', function(root, target, is_directory)
    status_calls = status_calls + 1
    if options.changes_for_call then return options.changes_for_call(status_calls, root, target, is_directory) end
    return options.changes
  end)
  stub(git_status, 'worktree_restore_command', function()
    if options.command_error then return nil, options.command_error end
    return options.restore_command or 'git --literal-pathspecs restore --worktree -- {}'
  end)

  stub(run, 'current_entry', function(command, callback, opts)
    captured.command, captured.callback, captured.opts = command, callback, opts
    if options.no_process then return nil, options.process_error or 'could not start Git restore' end
    return options.process or { pid = 42 }, nil
  end)

  stub(events, 'emit', function(name, data) emitted[#emitted + 1] = { name = name, data = data } end)

  local confirm_calls = 0
  local confirm_restore = H.stub(vim.fn, 'confirm', function(...)
    confirm_calls = confirm_calls + 1
    if options.confirm then return options.confirm(confirm_calls, ...) end
    return 1
  end)

  for _, extra in ipairs(options.extra_stubs or {}) do
    stubs[#stubs + 1] = H.stub(extra[1], extra[2], extra[3])
  end

  H.capture_messages()
  if options.before_restore then options.before_restore(captured, emitted) end
  local ok, result, err = pcall(git_restore.restore)
  if options.after_restore then options.after_restore(captured, emitted) end
  for index = #stubs, 1, -1 do
    stubs[index]()
  end
  confirm_restore()

  return {
    ok = ok,
    result = result,
    err = err,
    captured = captured,
    emitted = emitted,
    confirm_calls = confirm_calls,
    status_calls = status_calls,
  }
end

H.describe('git restore coverage', function()
  H.it('backs up files, symlinks, and directories before starting the restore', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local file = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local target = H.mkfile(root, 'target.txt', { 'TARGET' })
    local link = root .. '/link.txt'
    H.assert_true(H.symlink(target, link) == true, 'created a worktree symlink')
    local directory = H.mkdir(root, 'directory')
    H.mkfile(directory, 'inner.txt', { 'INNER' })
    local changes = { file, link, directory }
    local listing = fake_listing(root, file, 'file.txt')

    local outcome = run_restore({
      listing = listing,
      changes = changes,
      after_restore = function(captured, emitted)
        H.assert_true(type(captured.callback) == 'function', 'the Git restore callback is captured')
        captured.callback({ code = 1, stderr = 'restore failed' }, 1, root)
        captured.callback({ code = 1, stderr = '' }, 1, root)
        captured.callback({ code = 0 }, 1, root)
        H.assert_eq(#emitted, 3, 'each callback emits a post event')
        H.assert_false(emitted[1].data.success, 'a non-zero exit is a failure')
        H.assert_eq(emitted[1].data.error, 'restore failed', 'stderr is reported verbatim')
        H.assert_true(
          emitted[2].data.error:find('exited with status 1', 1, true) ~= nil,
          'an empty stderr falls back to the exit status'
        )
        H.assert_true(emitted[3].data.success, 'a zero exit is a success')
        H.assert_nil(emitted[3].data.error)
        H.assert_eq(emitted[3].data.root, root)
        H.assert_eq(#emitted[3].data.changes, 3, 'the event carries the restored change list')
        H.assert_eq(#emitted[3].data.backups, 3, 'the event carries the backup list')
      end,
    })

    H.assert_true(outcome.ok, 'restore completed: ' .. tostring(outcome.err))
    H.assert_true(outcome.result ~= nil, 'the started process is returned')
    local entries = trash.entries()
    H.assert_eq(#entries, 3, 'one trash entry exists per changed worktree entry')
    local by_original = {}
    for _, entry in ipairs(entries) do
      by_original[entry.original] = entry
      H.assert_eq(entry.purpose, 'git-restore-backup', 'the backup purpose is recorded')
    end
    H.assert_eq(vim.fn.readfile(by_original[file].path), { 'WORKTREE' }, 'file contents are preserved')
    H.assert_eq(vim.uv.fs_readlink(by_original[link].path), target, 'the symlink target is preserved')
    H.assert_eq(vim.fn.readfile(by_original[directory].path .. '/inner.txt'), { 'INNER' }, 'the tree is copied')

    H.assert_eq(outcome.confirm_calls, 1, 'exactly one confirmation is shown')
    H.assert_true(outcome.captured.opts.quiet_success, 'the restore runs quietly on success')
  end)

  H.it('reports a missing selected entry before inspecting or restoring Git state', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local outcome = run_restore({
      listing = fake_listing(root, nil, nil),
      changes = {},
    })

    H.assert_true(outcome.ok, 'a missing selection is handled normally')
    H.assert_nil(outcome.result)
    H.assert_eq(outcome.err, 'no selection')
    H.assert_eq(outcome.status_calls, 0, 'Git is not asked about a missing selection')
    H.assert_eq(outcome.confirm_calls, 0, 'no confirmation is shown')
    H.assert_notified('cannot restore Git changes', vim.log.levels.ERROR)
  end)

  H.it('reports a worktree inspection failure without prompting', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local target = H.mkfile(root, 'file.txt', { 'x' })
    local outcome = run_restore({
      listing = fake_listing(root, target, 'file.txt'),
      changes_for_call = function() return nil, 'git status failed' end,
    })

    H.assert_true(outcome.ok, 'an inspection failure is handled normally')
    H.assert_nil(outcome.result)
    H.assert_eq(outcome.err, 'git status failed')
    H.assert_eq(outcome.confirm_calls, 0, 'no confirmation is shown')
    H.assert_notified('cannot inspect Git changes', vim.log.levels.ERROR)
  end)

  H.it('refuses when the recheck fails or the change set moved during confirmation', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local target = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local listing = fake_listing(root, target, 'file.txt')

    local recheck = run_restore({
      listing = listing,
      changes_for_call = function(call) return call == 1 and { target } or nil, 'recheck failed' end,
    })
    H.assert_nil(recheck.result, 'a failed recheck refuses the restore')
    H.assert_eq(recheck.err, 'recheck failed')
    H.assert_notified('cannot recheck Git changes', vim.log.levels.ERROR)

    local first, second = target, root .. '/other.txt'
    local changed = run_restore({
      listing = listing,
      changes_for_call = function(call) return call == 1 and { first } or { second } end,
    })
    H.assert_nil(changed.result, 'a moved change set refuses the restore')
    H.assert_true(
      tostring(changed.err):find('changes changed while awaiting confirmation', 1, true) ~= nil,
      'the refusal explains the recheck: ' .. tostring(changed.err)
    )
    H.assert_eq(#trash.entries(), 0, 'nothing is backed up when the recheck changes')
    H.assert_notified('nothing was restored', vim.log.levels.WARN)
  end)

  H.it('refuses when the restore command cannot be prepared', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local target = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local outcome = run_restore({
      listing = fake_listing(root, target, 'file.txt'),
      changes = { target },
      command_error = 'unsupported Git version',
    })

    H.assert_nil(outcome.result, 'an unprepared command refuses the restore')
    H.assert_eq(outcome.err, 'unsupported Git version')
    H.assert_eq(#trash.entries(), 0, 'nothing is backed up before the command is known')
    H.assert_notified('cannot prepare Git restore', vim.log.levels.ERROR)
  end)

  H.it('reports partial backups when an unsupported entry cannot be saved', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local file = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local fifo = root .. '/pipe'
    local created, reason = H.mkfifo(fifo)
    if not created then H.skip(reason) end
    local outcome = run_restore({
      listing = fake_listing(root, file, 'file.txt'),
      changes = { file, fifo },
    })

    H.assert_nil(outcome.result, 'an unsupported worktree entry refuses the restore')
    H.assert_true(
      tostring(outcome.err):find('cannot back up unsupported worktree entry', 1, true) ~= nil,
      'the refusal names the unsupported entry: ' .. tostring(outcome.err)
    )
    H.assert_true(
      tostring(outcome.err):find('copies already saved in trash', 1, true) ~= nil,
      'already-saved copies are named: ' .. tostring(outcome.err)
    )
    H.assert_eq(#trash.entries(), 1, 'the file copied before the refusal remains in trash')
    H.assert_notified('cannot back up Git worktree changes', vim.log.levels.ERROR)
  end)

  H.it('reports a backup whose metadata cannot be written', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local file = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local outcome = run_restore({
      listing = fake_listing(root, file, 'file.txt'),
      changes = { file },
      extra_stubs = {
        { trash, 'write_metadata', function() return nil, 'metadata unavailable' end },
      },
    })

    H.assert_nil(outcome.result, 'a failed metadata write refuses the restore')
    H.assert_true(
      tostring(outcome.err):find('backup exists at', 1, true) ~= nil
        and tostring(outcome.err):find('metadata unavailable', 1, true) ~= nil,
      'the refusal names the backup and metadata error: ' .. tostring(outcome.err)
    )
    H.assert_notified('cannot back up Git worktree changes', vim.log.levels.ERROR)
  end)

  H.it('reports a symlink whose target cannot be read', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local target = H.mkfile(root, 'target.txt', { 'TARGET' })
    local link = root .. '/link.txt'
    H.assert_true(H.symlink(target, link) == true, 'created a worktree symlink')
    local real_readlink = vim.uv.fs_readlink
    local outcome = run_restore({
      listing = fake_listing(root, link, 'link.txt'),
      changes = { link },
      extra_stubs = {
        {
          vim.uv,
          'fs_readlink',
          function(path)
            if path == link then return nil, 'EIO: readlink failed' end
            return real_readlink(path)
          end,
        },
      },
    })

    H.assert_nil(outcome.result, 'an unreadable symlink refuses the restore')
    H.assert_true(
      tostring(outcome.err):find('could not read symlink', 1, true) ~= nil,
      'the refusal names the symlink: ' .. tostring(outcome.err)
    )
    H.assert_notified('cannot back up Git worktree changes', vim.log.levels.ERROR)
  end)

  H.it('emits a failure event when the restore process cannot start', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'worktree')
    local file = H.mkfile(root, 'file.txt', { 'WORKTREE' })
    local outcome = run_restore({
      listing = fake_listing(root, file, 'file.txt'),
      changes = { file },
      no_process = true,
      process_error = 'spawn refused',
    })

    H.assert_true(outcome.ok, 'a spawn failure is handled normally')
    H.assert_nil(outcome.result, 'no process is returned')
    H.assert_eq(outcome.err, 'spawn refused')
    H.assert_eq(#outcome.emitted, 1, 'the post event is still emitted')
    H.assert_eq(outcome.emitted[1].name, 'DirectGitRestorePost')
    H.assert_false(outcome.emitted[1].data.success, 'the event reports failure')
    H.assert_eq(outcome.emitted[1].data.error, 'spawn refused', 'the event carries the spawn error')
    H.assert_eq(outcome.emitted[1].data.root, root)
    H.assert_eq(outcome.emitted[1].data.target, file)
    H.assert_eq(#trash.entries(), 1, 'the backup made before the spawn failure remains')
  end)
end)
