-- tests/history/paste_journal_validation_spec.lua -- paste journal validation and failure behavior.
local H = require('tests.support.harness')

local function coordinator(overrides)
  local base = {
    notify_unavailable = function() end,
    action_paths = function() return {} end,
    copy_lines = function(lines) return vim.deepcopy(lines) end,
    preflight_locked = function()
      return {
        undo_lines = {},
        redo_lines = {},
        transaction_path = vim.fn.tempname(),
        undo_path = vim.fn.tempname(),
        redo_path = vim.fn.tempname(),
      }
    end,
    recovery = {
      settle_paste_pending = function() return {} end,
    },
    clear_transaction = function() return true end,
    commit_stacks = function() return true end,
  }
  for key, value in pairs(overrides or {}) do
    base[key] = value
  end
  return base
end

local function paste_action()
  local action = require('direct.action.action')
  local root = vim.fn.tempname()
  return action.Paste(root, root .. '-dst', { 'a.txt' }, { 'a.txt' })
end

H.describe('history paste journal validation and error handling', function()
  H.it('requires a Paste action for both begin entry points', function()
    local paste = require('direct.history.paste')
    local begun, err = paste.begin_paste({ name = 'touch' }, coordinator())
    H.assert_nil(begun)
    H.assert_eq(err, 'history.begin_paste: a Paste action is required')

    local begun_async, async_err = paste.begin_paste_async({ name = 'touch' }, function() end, coordinator())
    H.assert_nil(begun_async)
    H.assert_eq(async_err, 'history.begin_paste_async: a Paste action is required')
  end)

  H.it('reports an unavailable lock and a failed preflight', function()
    local paste = require('direct.history.paste')
    local lock = require('direct.history.lock')
    local notes = {}
    local restore = H.stub(lock, 'acquire', function() return nil, 'lock busy' end)
    local begun, err = paste.begin_paste(
      paste_action(),
      coordinator({
        notify_unavailable = function(message) notes[#notes + 1] = message end,
      })
    )
    restore()
    H.assert_nil(begun)
    H.assert_eq(err, 'lock busy')
    H.assert_eq(notes, { 'lock busy' }, 'the coordinator reports the unavailable lock')

    restore = H.stub(lock, 'acquire', function() return true end)
    local restored = 0
    local restore_release = H.stub(lock, 'release', function()
      restored = restored + 1
      return true
    end)
    begun, err = paste.begin_paste(
      paste_action(),
      coordinator({
        preflight_locked = function() return nil, 'preflight failed' end,
      })
    )
    restore_release()
    restore()
    H.assert_nil(begun)
    H.assert_eq(err, 'preflight failed')
    H.assert_eq(restored, 1, 'the lock is released when preflight fails')
  end)

  H.it('reports a journal write failure while holding the lock', function()
    local paste = require('direct.history.paste')
    local lock = require('direct.history.lock')
    local notes = {}
    local restore_lock = H.stub(lock, 'acquire', function() return true end)
    local restore_release = H.stub(lock, 'release', function() return true end)
    local restore_write = H.stub(paste, 'write_paste_journal', function() return nil, 'disk full' end)
    local begun, err = paste.begin_paste(
      paste_action(),
      coordinator({
        notify_unavailable = function(message) notes[#notes + 1] = message end,
      })
    )
    restore_write()
    restore_release()
    restore_lock()
    H.assert_nil(begun)
    H.assert_eq(err, 'disk full')
    H.assert_eq(notes, { 'disk full' }, 'the write failure is reported')
  end)

  H.it('reports an asynchronous lock failure through the callback', function()
    local paste = require('direct.history.paste')
    local lock = require('direct.history.lock')
    local restore = H.stub(lock, 'acquire_async', function(callback)
      callback(nil, 'async lock busy')
      return true
    end)
    local outcome
    local note
    paste.begin_paste_async(
      paste_action(),
      function(operation, err) outcome = { operation, err } end,
      coordinator({
        notify_unavailable = function(message) note = message end,
      })
    )
    restore()
    H.assert_nil(outcome[1])
    H.assert_eq(outcome[2], 'async lock busy')
    H.assert_eq(note, 'async lock busy')
  end)

  H.it('validates pending updates and restores the previous marker on write failure', function()
    local paste = require('direct.history.paste')
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'content' })
    local operation = { locked = true, transaction = { pending = vim.NIL } }

    local ok, err = paste.note_paste_pending(nil, {}, source, source)
    H.assert_nil(ok)
    H.assert_eq(err, 'invalid pending paste update')

    ok, err = paste.note_paste_pending(operation, { src = 'a/b', dst = 'b' }, source, source)
    H.assert_nil(ok)
    H.assert_eq(err, 'invalid paste entry name')

    ok, err = paste.note_paste_pending(operation, { src = 'a', dst = 'b' }, source .. '-missing', source)
    H.assert_nil(ok)
    H.assert_true(tostring(err):find('cannot identify paste source', 1, true) ~= nil, tostring(err))

    local restore = H.stub(paste, 'write_paste_journal', function() return nil, 'write failed' end)
    ok, err = paste.note_paste_pending(operation, { src = 'a', dst = 'b' }, source, source)
    restore()
    H.assert_nil(ok)
    H.assert_eq(err, 'write failed')
    H.assert_eq(operation.transaction.pending, vim.NIL, 'the pending marker is restored')
  end)

  H.it('validates completed updates and restores the pending marker on write failure', function()
    local paste = require('direct.history.paste')
    local operation = {
      locked = true,
      transaction = { completed = {}, pending = { src = 'a', dst = 'b' } },
    }
    local ok, err = paste.note_paste_complete(nil, { src = 'a', dst = 'b' })
    H.assert_nil(ok)
    H.assert_eq(err, 'invalid completed paste update')

    ok, err = paste.note_paste_complete(operation, { src = 'a', dst = 'other' })
    H.assert_nil(ok)
    H.assert_eq(err, 'completed paste entry does not match its durable intent')

    local restore = H.stub(paste, 'write_paste_journal', function() return nil, 'write failed' end)
    ok, err = paste.note_paste_complete(operation, { src = 'a', dst = 'b' })
    restore()
    H.assert_nil(ok)
    H.assert_eq(err, 'write failed')
    H.assert_eq(#operation.transaction.completed, 0, 'the completed entry is rolled back')
    H.assert_eq(operation.transaction.pending.src, 'a', 'the pending entry is restored')
  end)

  H.it('validates cancellation and restores the pending marker on write failure', function()
    local paste = require('direct.history.paste')
    local operation = {
      locked = true,
      transaction = { pending = { src = 'a', dst = 'b' } },
    }
    local ok, err = paste.cancel_paste_pending(operation, { src = 'a', dst = 'other' })
    H.assert_nil(ok)
    H.assert_eq(err, 'paste conflict does not match the pending destination')

    local restore = H.stub(paste, 'write_paste_journal', function() return nil, 'write failed' end)
    ok, err = paste.cancel_paste_pending(operation, { src = 'a', dst = 'b' })
    restore()
    H.assert_nil(ok)
    H.assert_eq(err, 'write failed')
    H.assert_eq(operation.transaction.pending.src, 'a', 'the pending entry is restored after cancellation')
  end)

  H.it('turns an exception during finish into an error and releases the lock', function()
    local paste = require('direct.history.paste')
    local lock = require('direct.history.lock')
    local released = 0
    local restore = H.stub(lock, 'release', function()
      released = released + 1
      return true
    end)
    local operation = { locked = true, transaction = {} }
    local done, err = paste.finish_paste(
      operation,
      coordinator({
        recovery = {
          settle_paste_pending = function() error('settle exploded', 0) end,
        },
      })
    )
    restore()
    H.assert_nil(done)
    H.assert_true(tostring(err):find('settle exploded', 1, true) ~= nil, tostring(err))
    H.assert_eq(released, 1, 'the lock is released even after the exception')
  end)
end)
