-- Targeted coverage for sync orchestration guards and failure seams.
-- These branches protect the buffer from partial work when the surrounding
-- register/history/trash services refuse a save.
local sync = require('tests.support.sync_helpers').new()
local H = sync.H
local buffer = sync.buffer
local fs = sync.fs
local history = sync.history
local register = sync.register
local clean_buffers = sync.clean_buffers
local history_lines = sync.history_lines
local HEADER = sync.HEADER

local pending = require('direct.pending')
local ui = require('direct.ui')

H.describe('sync: orchestration guards', function()
  H.it('a successful sync warns when trash retention cannot run', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    H.capture_messages()
    local trash = require('direct.trash')
    local restore = H.stub(trash, 'apply_retention', function() return false, 'retention unavailable' end)
    local ok, reason = listing:sync()
    restore()

    H.assert_true(ok == true, 'the save still succeeds: ' .. tostring(reason))
    H.assert_notified('direct: trash retention was skipped: retention unavailable', vim.log.levels.WARN)
  end)

  H.it('refuses when the directory cannot be re-read during sync', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    H.set_direct_rows(0, { 'keep.txt', 'added.txt' })
    H.capture_messages()
    local restore = H.stub(fs, 'read_dir_lines', function() return nil, 'EACCES' end)
    local ok, reason = listing:sync()
    restore()

    H.assert_nil(ok, 'the save is refused')
    H.assert_true(
      tostring(reason):find('E-DIRECT-SYNC-DIRECTORY-READ', 1, true) ~= nil,
      'the refusal is classified as a directory read failure: ' .. tostring(reason)
    )
    H.assert_true(vim.bo.modified, 'the listing keeps its edits for a later retry')
    H.assert_false(fs.exists(vim.fs.joinpath(ws, 'added.txt')), 'no entry is created before the read failure')
    H.assert_eq(history_lines('undo.log'), {}, 'no history is written before the read failure')
  end)

  H.it('aborts before filesystem effects when the auto-yank register write fails', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })
    H.mkfile(ws, 'gone.txt', { 'gone' })

    local listing = buffer.list(ws)
    H.set_direct_rows(0, { 'keep.txt' })
    H.capture_messages()
    local restore = H.stub(register, 'yank_deleted', function() return nil, 'register unavailable' end)
    local ok, reason = listing:sync()
    restore()

    H.assert_nil(ok, 'the save is refused')
    H.assert_eq(reason, 'register unavailable', 'the register error is surfaced')
    H.assert_true(fs.exists(vim.fs.joinpath(ws, 'gone.txt')), 'the refused delete leaves the entry in place')
    H.assert_eq(history_lines('undo.log'), { HEADER }, 'no action is recorded when the yank fails')
    H.assert_notified('could not yank deleted entries: register unavailable', vim.log.levels.ERROR)
  end)

  H.it('sync_async refuses while another direct operation is pending', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    H.capture_messages()
    local restore = H.stub(pending, 'refuse', function() return true end)
    local ok, reason = listing:sync_async(function() end)
    restore()

    H.assert_nil(ok, 'the async save is refused')
    H.assert_true(tostring(reason):find('E-DIRECT-SYNC-BUSY', 1, true) ~= nil, tostring(reason))
    H.assert_notified('E-DIRECT-SYNC-BUSY', vim.log.levels.WARN)
  end)

  H.it('sync_async refuses when the pending token cannot be acquired', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    H.capture_messages()
    local restore = H.stub(pending, 'begin', function() return nil, 'token table is full' end)
    local ok, reason = listing:sync_async(function() end)
    restore()

    H.assert_nil(ok, 'the async save is refused')
    H.assert_true(tostring(reason):find('E-DIRECT-SYNC-BUSY', 1, true) ~= nil, tostring(reason))
  end)

  H.it('sync_async reports a history lock refusal to its callback', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    local restore_acquire = H.stub(history.lock, 'acquire_async', function(callback)
      callback(false, 'history is locked elsewhere')
      return true
    end)
    local reported
    local restore_report = H.stub(ui, 'report_error', function(where, err) reported = { where, err } end)
    local result = { called = false }
    local started, start_err = listing:sync_async(function(ok, err)
      result.called = true
      result.ok = ok
      result.err = err
      error('the caller callback failed')
    end)
    restore_report()
    restore_acquire()

    H.assert_true(started == true, 'the async request started: ' .. tostring(start_err))
    H.assert_true(result.called, 'the refusal reaches the caller callback')
    H.assert_nil(result.ok, 'the callback receives a failed result')
    H.assert_true(tostring(result.err):find('E-DIRECT-SYNC-HISTORY', 1, true) ~= nil, tostring(result.err))
    H.assert_not_nil(reported, 'a throwing callback is reported')
    H.assert_eq(reported[1], 'complete sync', 'the report names the completion seam')
  end)

  H.it('sync_async refuses when the history lock cannot start', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    local restore = H.stub(history.lock, 'acquire_async', function() return false, 'history lock unavailable' end)
    local ok, reason = listing:sync_async(function() end)
    restore()

    H.assert_nil(ok, 'the async save is refused')
    H.assert_true(tostring(reason):find('E-DIRECT-SYNC-HISTORY', 1, true) ~= nil, tostring(reason))
    H.assert_false(pending.is_pending(), 'the refused request releases its pending token')
  end)

  H.it('sync_async fails the result when the history lock cannot be released', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    H.mkfile(ws, 'keep.txt', { 'keep' })

    local listing = buffer.list(ws)
    local notices = {}
    local restore_notify = H.stub(ui, 'notify', function(message, level) notices[#notices + 1] = { message, level } end)
    local restore_acquire = H.stub(history.lock, 'acquire_async', function(callback)
      callback(true)
      return true
    end)
    local restore_release = H.stub(history.lock, 'release', function() return false, 'release failed' end)
    local result = { called = false }
    local started = listing:sync_async(function(ok, err)
      result.called = true
      result.ok = ok
      result.err = err
    end)
    H.assert_true(started == true, 'the async request started')
    H.assert_true(vim.wait(2000, function() return result.called end), 'the async completion callback runs')
    restore_release()
    restore_acquire()
    restore_notify()

    H.assert_nil(result.ok, 'an unreleased lock turns success into failure')
    H.assert_true(
      tostring(result.err):find('could not release history lock: release failed', 1, true) ~= nil,
      tostring(result.err)
    )
    local warned = false
    for _, notice in ipairs(notices) do
      if tostring(notice[1]):find('could not release history lock: release failed', 1, true) then warned = true end
    end
    H.assert_true(warned, 'the release failure is reported to the user')
  end)
end)
