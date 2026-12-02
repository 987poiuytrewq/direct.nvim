-- Asynchronous and rare failure branches for filesystem actions.
--
-- action_spec covers the synchronous contracts and unpaste_spec the capture
-- phases. These tests drive the callback executors and trash reservation
-- reporting so a failed async action has the same diagnostics as its sync twin.

local H = require('tests.support.harness')
local M = require('direct.action.action')
local fs = require('direct.fs')
local paths = require('direct.paths')
local trash_metadata = require('direct.trash.metadata')

local function async_call(action)
  local done = { called = false }
  action._execute_async(function(ok, result, err)
    done.called = true
    done.ok = ok
    done.result = result
    done.err = err
  end)
  return done
end

local function notifications_contain(list, needle) return table.concat(list, '\n'):find(needle, 1, true) ~= nil end

H.describe('action asynchronous and failure branches', function()
  H.it('split_names treats a non-string field as no names', function()
    H.assert_eq(M.split_names(nil), {}, 'nil has no names')
    H.assert_eq(M.split_names(7), {}, 'a number has no names')
    H.assert_eq(M.split_names(' a b '), { 'a', 'b' }, 'spaces separate names')
  end)

  H.it('async Move refuses an occupied destination and close failures', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'source' })
    local destination = H.mkfile(sb.root, 'destination.txt', { 'destination' })
    local done = async_call(M.Move(source, destination))
    H.assert_true(done.called, 'an occupied destination completes synchronously')
    H.assert_false(done.ok)
    H.assert_true(tostring(done.err):find('destination exists', 1, true) ~= nil, tostring(done.err))

    local restore_close = H.stub(M, 'close_src_buffer', function() return nil, 'cannot close source' end)
    done = async_call(M.Move(source, sb.root .. '/free.txt'))
    restore_close()
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'cannot close source')
  end)

  H.it('async Remove reports a trash directory it cannot create', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'remove.txt', { 'payload' })
    local restore = H.stub(paths, 'ensure_data_dir', function() return nil, 'trash unavailable' end)
    local done = async_call(M.Remove(source))
    restore()
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'trash unavailable')
    H.assert_true(vim.uv.fs_lstat(source) ~= nil, 'the source is untouched')
  end)

  H.it('async Remove cleans metadata after a failed rename and warns if cleanup fails', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'remove.txt', { 'payload' })
    local restore_rename = H.stub(
      fs,
      'rename_async',
      function(_, _, callback) callback(false, nil, 'rename denied') end
    )
    local restore_clear = H.stub(trash_metadata, 'clear', function() return nil, 'clear denied' end)
    local notifications = {}
    local restore_notify = H.stub(
      M.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local done = async_call(M.Remove(source))

    restore_notify()
    restore_clear()
    restore_rename()
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'rename denied')
    H.assert_true(
      notifications_contain(notifications, 'could not remove unused trash metadata'),
      'cleanup failure is reported'
    )
  end)

  H.it('Restore keeps the entry when its trash slot cannot be reserved', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'trash-slot', { 'restored' })
    local destination = vim.fs.joinpath(sb.root, 'restored.txt')
    local restore = H.stub(trash_metadata, 'write_reservation', function() return nil, 'reserve denied' end)
    local notifications = {}
    local restore_notify = H.stub(
      M.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = M.Restore(source, destination)['do']()

    restore_notify()
    restore()
    H.assert_true(result, 'the entry is still restored: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(destination), { 'restored' }, 'the contents moved to the destination')
    H.assert_true(
      notifications_contain(notifications, 'could not reserve its trash slot'),
      'the reservation warning is shown'
    )
    H.assert_eq(vim.fn.readfile(source), {}, 'an empty marker keeps the slot occupied')
  end)

  H.it('RestoreDirectory warns when the empty slot marker cannot be created', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'trash-dir')
    local destination = vim.fs.joinpath(sb.root, 'restored-dir')
    local restore = H.stub(fs, 'mkdir_exclusive', function() return nil, 'marker denied' end)
    local notifications = {}
    local restore_notify = H.stub(
      M.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = M.RestoreDirectory(source, destination)['do']()

    restore_notify()
    restore()
    H.assert_true(result, 'the directory is still restored: ' .. tostring(err))
    H.assert_eq(vim.fn.isdirectory(destination), 1, 'the directory moved to the destination')
    H.assert_true(
      notifications_contain(notifications, 'could not reserve its trash slot'),
      'the missing marker is reported'
    )
  end)

  H.it('warns when a directory delete copies across filesystems to trash', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'cross-device')
    H.mkfile(source, 'inside.txt', { 'payload' })
    local real_stat = fs.stat
    local trash_root = paths.data_dir_path('trash')
    local restore_stat = H.stub(fs, 'stat', function(path)
      local stat = real_stat(path)
      if stat and tostring(path):sub(1, #trash_root) == trash_root then stat.dev = (stat.dev or 0) + 20000 end
      return stat
    end)
    local real_lstat = vim.uv.fs_lstat
    local restore_lstat = H.stub(vim.uv, 'fs_lstat', function(path)
      local stat, err, code = real_lstat(path)
      if stat and path == source then stat.dev = (stat.dev or 0) + 10000 end
      return stat, err, code
    end)
    local notifications = {}
    local restore_notify = H.stub(
      M.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local removed, err = M.RemoveDirectory(source)['do']()

    restore_notify()
    restore_stat()
    restore_lstat()
    H.assert_true(removed, 'the directory delete succeeds: ' .. tostring(err))
    H.assert_true(
      notifications_contain(notifications, 'copies its directory tree across filesystems'),
      'the slow cross-filesystem copy is explained'
    )
  end)

  H.it('async Restore reports a source buffer that cannot be closed', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'trash-slot', { 'payload' })
    local restore = H.stub(M, 'close_src_buffer', function() return nil, 'cannot close restore source' end)
    local done = async_call(M.Restore(source, vim.fs.joinpath(sb.root, 'restored.txt')))
    restore()
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'cannot close restore source')
  end)

  H.it('Paste falls back to the register directory when resolve returns nil', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'register')
    H.mkfile(source, 'entry.txt', { 'payload' })
    local destination = H.mkdir(sb.root, 'target')
    local register = require('direct.register')
    local restore = H.stub(register, 'resolve', function() return nil end)

    local pasted = M.Paste(source, destination, { 'entry.txt' }, { 'entry.txt' })['do']()

    restore()
    H.assert_eq(pasted, vim.fs.joinpath(destination, 'entry.txt'), 'the fallback join copies the entry')
    H.assert_eq(vim.fn.readfile(vim.fs.joinpath(destination, 'entry.txt')), { 'payload' })
  end)

  H.it('async Paste reports before-copy and after-copy journal failures', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'register')
    H.mkfile(source, 'entry.txt', { 'payload' })
    local destination = H.mkdir(sb.root, 'target')

    local paste = M.Paste(source, destination, { 'entry.txt' }, { 'entry.txt' })
    paste._before_copy = function() return false, 'journal could not start' end
    local done = async_call(paste)
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'journal could not start')

    local second_destination = H.mkdir(sb.root, 'target-two')
    paste = M.Paste(source, second_destination, { 'entry.txt' }, { 'entry.txt' })
    paste._after_copy = function() return false, 'journal could not record' end
    done = async_call(paste)
    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'journal could not record')
  end)

  H.it('async Paste reports a prompt hook that cannot release the lock', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'register')
    H.mkfile(source, 'entry.txt', { 'payload' })
    local destination = H.mkdir(sb.root, 'target')
    H.mkfile(destination, 'entry.txt', { 'existing' })
    local paste = M.Paste(source, destination, { 'entry.txt' }, { 'entry.txt' })
    paste._before_prompt = function() return false, 'prompt lock release failed' end

    local done = async_call(paste)

    H.assert_true(done.called)
    H.assert_false(done.ok)
    H.assert_eq(done.err, 'prompt lock release failed')
  end)

  H.it('async Paste skips unsupported register entries with a warning', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'register')
    local fifo = vim.fs.joinpath(source, 'pipe')
    local made, reason = H.mkfifo(fifo)
    if not made then H.skip(reason) end
    local destination = H.mkdir(sb.root, 'target')
    local notifications = {}
    local restore_notify = H.stub(
      M.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local done = async_call(M.Paste(source, destination, { 'pipe' }, { 'pipe' }))

    restore_notify()
    H.assert_true(done.called)
    H.assert_true(done.ok, 'an unsupported entry is skipped, not fatal')
    H.assert_true(notifications_contain(notifications, 'Skipped unsupported register entry'), 'the skip is explained')
  end)
end)
