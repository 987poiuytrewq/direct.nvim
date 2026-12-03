-- Git worktree restore refusal and process-result behavior.
--
-- git_restore_spec covers the confirmed happy path. These tests inject status,
-- backup, and process failures so the command reports them without losing work
-- or emitting a misleading success event.

local H = require('tests.support.harness')
local buffer = require('direct.buffer.buffer')
local git = require('direct.git')
local git_restore = require('direct.git_restore')
local paths = require('direct.paths')
local run = require('direct.run')
local trash = require('direct.trash')
local ui = require('direct.ui')

local function listing_for(target)
  return {
    root = '/repo',
    get_entry_path = function()
      if type(target) == 'table' then return target.path, target.err end
      return target
    end,
    get_entry_record = function() return { name = 'entry' } end,
  }
end

local function with_restore_env(target, overrides, fn)
  overrides = overrides or {}
  local restore_listing = H.stub(buffer, 'restore', function() return listing_for(target) end)
  local restore_cancel = H.stub(buffer, 'cancel_git_status', function() end)
  local restore_refresh = H.stub(buffer, 'refresh_git_status', function() end)
  local restore_changes =
    H.stub(git, 'worktree_changes', overrides.worktree_changes or function() return { '/repo/file.txt' } end)
  local restore_command = H.stub(
    git,
    'worktree_restore_command',
    overrides.worktree_restore_command or function() return 'git restore -- {}' end
  )
  local restore_run = H.stub(run, 'current_entry', overrides.current_entry or function() return { handle = true } end)
  local restore_confirm = H.stub(vim.fn, 'confirm', overrides.confirm or function() return 1 end)
  local notifications = {}
  local restore_notify = H.stub(
    ui,
    'notify',
    function(message) notifications[#notifications + 1] = tostring(message) end
  )
  local run_case = fn or function() return git_restore.restore() end
  local ok, result, err = xpcall(run_case, function(e) return debug.traceback(tostring(e), 2) end)
  restore_notify()
  restore_confirm()
  restore_run()
  restore_command()
  restore_changes()
  restore_refresh()
  restore_cancel()
  restore_listing()
  if not ok then error(result, 0) end
  return result, err, notifications
end

local function text(list) return table.concat(list, '\n') end

H.describe('Git restore refusals and process results', function()
  H.it('reports an unavailable selected path or Git status', function()
    local result, err, notifications = with_restore_env({ err = 'row vanished' })
    H.assert_nil(result, 'a missing row does not start a restore')
    H.assert_eq(err, 'row vanished', 'the path error is returned')
    H.assert_true(
      text(notifications):find('cannot restore Git changes: row vanished', 1, true) ~= nil,
      'the path error is shown'
    )

    result, err, notifications = with_restore_env('/repo/file.txt', {
      worktree_changes = function() return nil, 'git status failed' end,
    })
    H.assert_nil(result, 'an unavailable status does not start a restore')
    H.assert_eq(err, 'git status failed', 'the status error is returned')
    H.assert_true(
      text(notifications):find('cannot inspect Git changes: git status failed', 1, true) ~= nil,
      'the status error is shown'
    )
  end)

  H.it('refuses when the recheck fails or the change set moved', function()
    local calls = 0
    local result, err, notifications = with_restore_env('/repo/file.txt', {
      worktree_changes = function()
        calls = calls + 1
        if calls == 1 then return { '/repo/a.txt' } end
        return nil, 'recheck failed'
      end,
    })
    H.assert_nil(result, 'a failed recheck cancels the restore')
    H.assert_eq(err, 'recheck failed')
    H.assert_true(text(notifications):find('cannot recheck Git changes: recheck failed', 1, true) ~= nil)

    calls = 0
    result, err, notifications = with_restore_env('/repo/file.txt', {
      worktree_changes = function()
        calls = calls + 1
        return calls == 1 and { '/repo/a.txt' } or { '/repo/b.txt' }
      end,
    })
    H.assert_nil(result, 'a changed worktree cancels the restore')
    H.assert_true(
      tostring(err):find('Git worktree changes changed while awaiting confirmation', 1, true) ~= nil,
      tostring(err)
    )
    H.assert_true(text(notifications):find('nothing was restored', 1, true) ~= nil, 'the cancellation is explained')
  end)

  H.it('reports a restore command that cannot be prepared', function()
    local result, err, notifications = with_restore_env('/repo/file.txt', {
      worktree_restore_command = function() return nil, 'unsupported Git version' end,
    })
    H.assert_nil(result)
    H.assert_eq(err, 'unsupported Git version')
    H.assert_true(
      text(notifications):find('cannot prepare Git restore: unsupported Git version', 1, true) ~= nil,
      'the preparation failure is shown'
    )
  end)

  H.it('reports a backup directory that cannot be created', function()
    local restore = H.stub(paths, 'ensure_data_dir', function() return nil, 'no writable data directory' end)
    local result, err, notifications = with_restore_env('/repo/file.txt')
    restore()
    H.assert_nil(result)
    H.assert_eq(err, 'cannot back up Git worktree changes: no writable data directory')
    H.assert_true(text(notifications):find('cannot back up Git worktree changes', 1, true) ~= nil)
  end)

  H.it('reports a backup whose metadata cannot be written and lists saved partial copies', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'tracked.txt', { 'worktree' })
    local restore_metadata = H.stub(trash, 'write_metadata', function() return nil, 'sidecar disk full' end)
    local result, err, notifications = with_restore_env(target, {
      worktree_changes = function() return { target } end,
    })
    restore_metadata()
    H.assert_nil(result)
    H.assert_true(tostring(err):find('metadata failed: sidecar disk full', 1, true) ~= nil, tostring(err))
    H.assert_true(
      text(notifications):find('copies already saved in trash', 1, true) ~= nil,
      'the partial backup is reported'
    )
  end)

  H.it('refuses an unsupported worktree entry type', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'special', { 'worktree' })
    local real_lstat = vim.uv.fs_lstat
    local restore_lstat = H.stub(vim.uv, 'fs_lstat', function(path)
      if path == target then return { type = 'fifo' } end
      return real_lstat(path)
    end)
    local result, err, notifications = with_restore_env(target, {
      worktree_changes = function() return { target } end,
    })
    restore_lstat()
    H.assert_nil(result)
    H.assert_true(tostring(err):find('cannot back up unsupported worktree entry', 1, true) ~= nil, tostring(err))
    H.assert_true(text(notifications):find('cannot back up Git worktree changes', 1, true) ~= nil)
  end)

  H.it('backs up symlinks and directory trees before starting the restore', function()
    local sb = H.sandbox()
    local directory = H.mkdir(sb.root, 'directory')
    H.mkfile(directory, 'inside.txt', { 'inside' })
    local link_target = H.mkfile(sb.root, 'link-target.txt', { 'target' })
    local link = vim.fs.joinpath(sb.root, 'link')
    H.assert_true(H.symlink(link_target, link) == true, 'create a worktree symlink')
    local saved = {}
    local result, err, notifications = with_restore_env(link, {
      worktree_changes = function() return { link, directory } end,
      current_entry = function(command, _callback)
        saved.command = command
        return nil, 'process did not start'
      end,
    })
    H.assert_nil(result, 'a process that cannot start returns no handle')
    H.assert_eq(err, 'process did not start')
    H.assert_true(
      text(notifications):find('pre-restore worktree copies saved in trash', 1, true) ~= nil,
      'the backups are announced'
    )
    H.assert_true(saved.command == 'git restore -- {}', 'the restore command is forwarded to the runner')
    local entries = trash.entries()
    local kinds = {}
    for _, entry in ipairs(entries) do
      kinds[entry.kind] = true
    end
    H.assert_true(kinds.link == true, 'the symlink is backed up as a link')
    H.assert_true(kinds.directory == true, 'the directory tree is backed up')
  end)

  H.it('reports a nonzero restore result with stderr in its post event', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'tracked.txt', { 'worktree' })
    local event
    local group = vim.api.nvim_create_augroup('direct_git_restore_failure_spec', { clear = true })
    vim.api.nvim_create_autocmd('User', {
      group = group,
      pattern = 'DirectGitRestorePost',
      callback = function(args) event = vim.deepcopy(args.data) end,
    })
    local result = with_restore_env(target, {
      worktree_changes = function() return { target } end,
      current_entry = function(_command, callback, opts)
        H.assert_true(opts.quiet_success, 'success output is quiet')
        callback({ code = 7, stderr = 'fatal: cannot restore\n' })
        return { handle = true }
      end,
    })
    pcall(vim.api.nvim_del_augroup_by_id, group)
    H.assert_not_nil(result, 'the process handle is returned even when it later fails')
    H.assert_not_nil(event, 'a post event is emitted')
    H.assert_false(event.success, 'the event records failure')
    H.assert_eq(event.error, 'fatal: cannot restore\n', 'the event carries stderr')
  end)
end)
