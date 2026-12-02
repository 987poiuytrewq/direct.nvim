-- tests/action/unpaste_failure_spec.lua -- refusal and rollback behavior.
local H = require('tests.support.harness')
local M = require('direct.action.action')
local fs = require('direct.fs')
local paths = require('direct.paths')
local trash_metadata = require('direct.trash.metadata')

local function run_async(action)
  local outcome
  H.assert_true(
    M.execute_async(action, function(ok, result, err) outcome = { ok = ok, result = result, err = err } end),
    'async dispatch starts'
  )
  H.assert_true(vim.wait(2000, function() return outcome ~= nil end), 'async dispatch settles')
  return outcome
end

local function write_register_content(dir)
  local home = paths.data_dir('register')
  vim.fn.writefile({ dir }, paths.join(home, 'content'))
end

-- prepare_unpaste -> action, dst, reg for a healthy file paste.
local function prepare_unpaste(sb, names)
  local reg = H.mkdir(sb.root, 'reg')
  local dst = H.mkdir(sb.root, 'dst')
  for _, name in ipairs(names) do
    H.mkfile(reg, name, { 'PASTE' })
    H.mkfile(dst, name, { 'PASTE' })
  end
  write_register_content(reg)
  return M.Unpaste(dst, reg, names, names), dst, reg
end

H.describe('action: single-entry refusal and cleanup behavior', function()
  H.it('reports async destination and close failures', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'source' })
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'occupied' })

    local outcome = run_async(M.Move(source, occupied))
    H.assert_nil(outcome.result, 'an occupied destination is refused')
    H.assert_true(tostring(outcome.err):find('destination exists', 1, true) ~= nil, tostring(outcome.err))

    local restore = H.stub(M, 'close_src_buffer', function() return nil, 'cannot close buffer' end)
    outcome = run_async(M.Move(source, sb.root .. '/moved.txt'))
    restore()
    H.assert_nil(outcome.result, 'a close failure stops the move')
    H.assert_eq(outcome.err, 'cannot close buffer')
  end)

  H.it('defers a trash resolution failure and reports it asynchronously', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'source' })
    local action = M.Remove(source)
    action.dst = nil
    local restore = H.stub(M.paths, 'ensure_data_dir', function() return nil, 'data directory unavailable' end)
    local outcome = run_async(action)
    restore()
    H.assert_nil(outcome.result, 'the remove is refused')
    H.assert_eq(outcome.err, 'data directory unavailable')
  end)

  H.it('reports an async restore close failure and a reservation failure', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'trash-file', { 'payload' })
    local restore = H.stub(M, 'close_src_buffer', function() return nil, 'cannot close buffer' end)
    local outcome = run_async(M.Restore(source, sb.root .. '/restored.txt'))
    restore()
    H.assert_nil(outcome.result, 'the restore is refused')
    H.assert_eq(outcome.err, 'cannot close buffer')

    local trash_file = H.mkfile(sb.root, 'trash-file-2', { 'payload' })
    H.capture_messages()
    restore = H.stub(trash_metadata, 'write_reservation', function() return nil, 'reserve failed' end)
    local restored = M.Restore(trash_file, sb.root .. '/restored-2.txt')['do']()
    restore()
    H.assert_true(restored == true, 'the file still restores')
    H.assert_notified('could not reserve its trash slot', vim.log.levels.WARN)

    local trash_dir = H.mkdir(sb.root, 'trash-dir')
    H.mkfile(trash_dir, 'child.txt', { 'child' })
    H.capture_messages()
    restore = H.stub(trash_metadata, 'write_reservation', function() return nil, 'reserve failed' end)
    local restore_mkdir = H.stub(M.fs, 'mkdir_exclusive', function() return nil, 'marker failed' end)
    restored = M.RestoreDirectory(trash_dir, sb.root .. '/restored-dir')['do']()
    restore_mkdir()
    restore()
    H.assert_true(restored == true, 'the directory still restores')
    H.assert_notified('could not reserve its trash slot', vim.log.levels.WARN)
    H.assert_notified('could not reserve its trash slot', vim.log.levels.WARN)
  end)

  H.it('splits nil and empty name fields safely', function()
    H.assert_eq(M.split_names(nil), {}, 'nil names become an empty list')
    H.assert_eq(M.split_names('a b'), { 'a', 'b' }, 'space-separated names split')
    H.assert_true(type(M.describe_action({})) == 'string', 'a table without describe() falls back to tostring')
  end)
end)

H.describe('action: Unpaste preflight failures', function()
  H.it('refuses an unsupported pasted entry type', function()
    local sb = H.sandbox()
    local reg = H.mkdir(sb.root, 'reg')
    local dst = H.mkdir(sb.root, 'dst')
    local created = H.mkfifo(vim.fs.joinpath(dst, 'pipe'))
    if not created then H.skip('POSIX FIFOs are unavailable') end
    write_register_content(reg)

    local action = M.Unpaste(dst, reg, { 'pipe' }, { 'pipe' })
    local ok, err = action['do']()
    H.assert_nil(ok, 'the unsupported entry blocks Unpaste')
    H.assert_true(tostring(err):find('unsupported pasted entry type', 1, true) ~= nil, tostring(err))
  end)

  H.it('refuses a pasted file whose bytes no longer match the register', function()
    local sb = H.sandbox()
    local action, dst = prepare_unpaste(sb, { 'copy.txt' })
    H.mkfile(dst, 'copy.txt', { 'CHANGED' })

    local ok, err = action['do']()
    H.assert_nil(ok, 'the mismatch blocks Unpaste')
    H.assert_true(tostring(err):find('pasted entry does not match register content', 1, true) ~= nil, tostring(err))
  end)

  H.it('refuses a journal plan that no longer matches the live entry', function()
    local sb = H.sandbox()
    local action, dst = prepare_unpaste(sb, { 'copy.txt' })
    action._journal_items = {
      {
        src = 'copy.txt',
        dst = 'copy.txt',
        identity = { inode = 'stale-inode' },
        quarantine = vim.fs.joinpath(dst, 'quarantine'),
      },
    }

    local ok, err = action['do']()
    H.assert_nil(ok, 'the stale plan blocks Unpaste')
    H.assert_true(tostring(err):find('journaled Unpaste plan no longer matches', 1, true) ~= nil, tostring(err))
  end)
end)

H.describe('action: Unpaste capture and deletion failures', function()
  H.it('restores a captured entry when the next capture fails', function()
    local sb = H.sandbox()
    local action, dst = prepare_unpaste(sb, { 'copy.txt' })
    local entry = vim.fs.joinpath(dst, 'copy.txt')
    local identity = fs.entry_identity(entry)
    local occupied = H.mkfile(dst, 'occupied-quarantine', { 'occupied' })
    action._journal_items = {
      {
        src = 'copy.txt',
        dst = 'copy.txt',
        identity = identity,
        quarantine = occupied,
      },
    }

    H.capture_messages()
    local ok, err = action['do']()
    H.assert_nil(ok, 'the occupied quarantine blocks the capture')
    H.assert_true(tostring(err):find('could not capture pasted entry', 1, true) ~= nil, tostring(err))
    H.assert_notified('could not restore Unpaste quarantine', vim.log.levels.ERROR)
    H.assert_true(H.exists(dst, 'copy.txt'), 'the pasted entry is still present')
  end)

  H.it('preserves captured quarantine paths when journaling is active', function()
    local sb = H.sandbox()
    local action, dst = prepare_unpaste(sb, { 'copy.txt' })
    local entry = vim.fs.joinpath(dst, 'copy.txt')
    local occupied = H.mkfile(dst, 'occupied-quarantine', { 'occupied' })
    action._on_unpaste_begin = function() return true end
    action._journal_items = {
      {
        src = 'copy.txt',
        dst = 'copy.txt',
        identity = fs.entry_identity(entry),
        quarantine = occupied,
      },
    }

    H.capture_messages()
    local ok, err = action['do']()
    H.assert_nil(ok, 'the capture fails')
    H.assert_notified('Unpaste quarantine preserved at', vim.log.levels.ERROR)
    H.assert_true(tostring(err):find('could not capture pasted entry', 1, true) ~= nil, tostring(err))
  end)

  H.it('reports a recording failure after capture', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    action._after_unpaste_capture = function() return nil, 'record failed' end

    local ok, err = action['do']()
    H.assert_nil(ok, 'the recording failure blocks deletion')
    H.assert_true(tostring(err):find('could not record captured Unpaste entry', 1, true) ~= nil, tostring(err))
  end)

  H.it('restores a captured entry that changed before re-verification', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    action._after_unpaste_capture = function(_, item)
      vim.fn.writefile({ 'CHANGED' }, item.quarantine)
      return true
    end

    local ok, err = action['do']()
    H.assert_nil(ok, 'the changed entry is refused')
    H.assert_true(
      tostring(err):find('captured entry no longer matches register content', 1, true) ~= nil,
      tostring(err)
    )
  end)

  H.it('preserves a changed capture when journaling is active', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    action._on_unpaste_begin = function() return true end
    action._after_unpaste_capture = function(_, item)
      vim.fn.writefile({ 'CHANGED' }, item.quarantine)
      return true
    end

    H.capture_messages()
    local ok = action['do']()
    H.assert_nil(ok, 'the changed entry is refused')
    H.assert_notified('Unpaste quarantine preserved at', vim.log.levels.ERROR)
  end)

  H.it('reports a deletion-preparation failure', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    action._before_unpaste_delete = function() return nil, 'delete prep failed' end

    local ok, err = action['do']()
    H.assert_nil(ok, 'deletion preparation failure is surfaced')
    H.assert_true(tostring(err):find('could not prepare Unpaste deletion', 1, true) ~= nil, tostring(err))
  end)

  H.it('detects a quarantine whose identity changed before deletion', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    action._before_unpaste_delete = function(captured)
      for _, item in ipairs(captured) do
        os.remove(item.quarantine)
      end
      return true
    end

    H.capture_messages()
    local ok, err = action['do']()
    H.assert_nil(ok, 'the changed quarantine is refused')
    H.assert_notified('Unpaste quarantine changed', vim.log.levels.ERROR)
    H.assert_true(tostring(err):find('captured entry changed before deletion', 1, true) ~= nil, tostring(err))
  end)

  H.it('detects changed quarantine contents before deletion', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt', 'second.txt' })
    action._before_unpaste_delete = function(captured)
      vim.fn.writefile({ 'CHANGED' }, captured[1].quarantine)
      return true
    end

    H.capture_messages()
    local ok, err = action['do']()
    H.assert_nil(ok, 'the changed contents are refused')
    H.assert_notified('Unpaste entry preserved at', vim.log.levels.ERROR)
    H.assert_true(tostring(err):find('captured entry changed before deletion', 1, true) ~= nil, tostring(err))
  end)

  H.it('reports a deletion that raises and preserves remaining quarantine paths', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    local restore = H.stub(M.fs, 'rm_file', function() error('delete exploded', 0) end)
    H.capture_messages()
    local ok, err = action['do']()
    restore()
    H.assert_nil(ok, 'the deletion failure is refused')
    H.assert_notified('Unpaste entry preserved at', vim.log.levels.ERROR)
    H.assert_true(tostring(err):find('could not delete captured entry', 1, true) ~= nil, tostring(err))
  end)

  H.it('reports an allocation failure for a quarantine path', function()
    local sb = H.sandbox()
    local action = prepare_unpaste(sb, { 'copy.txt' })
    local restore = H.stub(M.fs, 'unique_temp_path', function() return nil, 'no name' end)
    local ok, err = action['do']()
    restore()
    H.assert_nil(ok, 'the allocation failure blocks Unpaste')
    H.assert_true(tostring(err):find('could not capture pasted entry', 1, true) ~= nil, tostring(err))
  end)
end)
