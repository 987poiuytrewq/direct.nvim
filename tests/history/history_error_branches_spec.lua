-- Error and validation branches for the history coordinator.
--
-- These tests inject lock, journal, backup, and executor failures through the
-- module seams. They assert the public contract: no stack is silently changed,
-- the error is returned, and the user gets the specific diagnostic.

local H = require('tests.support.harness')
local action = require('direct.action.action')
local history = require('direct.history.history')
local lock = require('direct.history.lock')
local log = require('direct.log')
local paths = require('direct.paths')

local function history_dir(sb)
  local directory = vim.fs.joinpath(sb.data_home, 'direct', 'history')
  vim.fn.mkdir(directory, 'p')
  return directory
end

local function write_stack(sb, name, bytes)
  local path = vim.fs.joinpath(history_dir(sb), name)
  H.assert_true(log.write_raw_atomic(path, bytes), 'write ' .. name)
  return path
end

H.describe('history coordinator failure branches', function()
  H.it('reports a lock that cannot be released after the callback', function()
    local restore_acquire = H.stub(lock, 'acquire', function() return true end)
    local restore_release = H.stub(lock, 'release', function() return nil, 'release failed' end)
    local notifications = {}
    local restore_notify = H.stub(
      history.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = history.with_lock(function() return 7 end)

    restore_notify()
    restore_release()
    restore_acquire()
    H.assert_nil(result, 'the callback result is withheld when the lock leaks')
    H.assert_eq(err, 'release failed')
    H.assert_true(
      table.concat(notifications, '\n'):find('history unavailable: release failed', 1, true) ~= nil,
      'the release failure is reported'
    )
  end)

  H.it('preserves a malformed recovery journal and blocks preflight and reset', function()
    local sb = H.sandbox()
    write_stack(sb, 'transaction.json', 'not a transaction\n')

    local result, err = history.preflight()
    H.assert_nil(result, 'preflight refuses a malformed journal')
    H.assert_true(tostring(err):find('history recovery journal is malformed', 1, true) ~= nil, tostring(err))

    local reset, reset_err = history.reset_history()
    H.assert_nil(reset, 'reset also refuses a malformed journal')
    H.assert_true(
      tostring(reset_err):find('history recovery journal is malformed', 1, true) ~= nil,
      tostring(reset_err)
    )
  end)

  H.it('reports a legacy backup that cannot allocate a name', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', '#direct-history-v2\nmv\t/a\t/b\n')
    local restore = H.stub(log, 'write_raw_exclusive', function() return nil, 'name exists', 'EEXIST' end)
    local notifications = {}
    local restore_notify = H.stub(
      history.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = history.preflight()

    restore_notify()
    restore()
    H.assert_nil(result)
    H.assert_eq(err, 'could not allocate a unique history backup path')
    H.assert_true(
      table.concat(notifications, '\n'):find('could not back up legacy history', 1, true) ~= nil,
      'the failed legacy backup is reported'
    )
  end)

  H.it('reports legacy and fresh history directories that cannot be created', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', '#direct-history-v2\nmv\t/a\t/b\n')
    local restore_dir = H.stub(paths, 'ensure_data_dir', function() return nil, 'no data directory' end)
    local result, err = history.preflight()
    restore_dir()
    H.assert_nil(result)
    H.assert_eq(err, 'no data directory')

    H.sandbox()
    local restore_fresh = H.stub(paths, 'ensure_data_dir', function() return nil, 'fresh dir denied' end)
    result, err = history.preflight()
    restore_fresh()
    H.assert_nil(result)
    H.assert_eq(err, 'fresh dir denied')
  end)

  H.it('reports reset directory, backup, and stack-write failures', function()
    H.sandbox()
    local restore_dir = H.stub(paths, 'ensure_data_dir', function() return nil, 'reset dir denied' end)
    local result, err = history.reset_history()
    restore_dir()
    H.assert_nil(result)
    H.assert_eq(err, 'reset dir denied')

    local sb = H.sandbox()
    write_stack(sb, 'undo.log', history.HEADER .. '\n')
    local restore_backup = H.stub(log, 'write_raw_exclusive', function() return nil, 'backup exists', 'EEXIST' end)
    result, err = history.reset_history()
    restore_backup()
    H.assert_nil(result)
    H.assert_eq(err, 'could not allocate a unique history backup path')

    H.sandbox()
    history.preflight()
    local real_write = log.write_raw_atomic
    local restore_write = H.stub(log, 'write_raw_atomic', function(path, bytes)
      if tostring(path):find('transaction.json', 1, true) then return nil, 'reset transaction denied' end
      return real_write(path, bytes)
    end)
    result, err = history.reset_history()
    restore_write()
    H.assert_nil(result)
    H.assert_eq(err, 'reset transaction denied')
  end)

  H.it('notifies a reset that had no files to back up', function()
    local sb = H.sandbox()
    history_dir(sb)
    local notifications = {}
    local restore = H.stub(
      history.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = history.reset_history()

    restore()
    H.assert_true(result, 'a fresh reset succeeds: ' .. tostring(err))
    H.assert_true(
      table.concat(notifications, '\n'):find('history reset; no history files needed backup', 1, true) ~= nil,
      'the empty backup set is stated'
    )
  end)

  H.it('warns when register pruning fails after a commit', function()
    local sb = H.sandbox()
    history.preflight()
    local register = require('direct.register')
    local restore = H.stub(register, 'prune_unreferenced', function() return nil, 'prune denied' end)
    local notifications = {}
    local restore_notify = H.stub(
      history.ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    local result, err = history.log(action.Touch(vim.fs.joinpath(sb.root, 'logged.txt')))

    restore_notify()
    restore()
    H.assert_true(result, 'the history entry is still committed: ' .. tostring(err))
    H.assert_true(
      table.concat(notifications, '\n'):find('could not clean old register copies: prune denied', 1, true) ~= nil,
      'the prune failure is a warning, not a lost log entry'
    )
  end)

  H.it('reports history that cannot be serialized or written', function()
    local sb = H.sandbox()
    history.preflight()
    local restore_serialize = H.stub(history.action, 'serialize', function() return nil, 'cannot encode action' end)
    local result, err = history.log(action.Touch(vim.fs.joinpath(sb.root, 'one.txt')))
    restore_serialize()
    H.assert_nil(result)
    H.assert_eq(err, 'cannot encode action')

    local real_write = log.write_raw_atomic
    local restore_write = H.stub(log, 'write_raw_atomic', function(path, bytes)
      if tostring(path):find('transaction.json', 1, true) then return nil, 'history write denied' end
      return real_write(path, bytes)
    end)
    result, err = history.log(action.Touch(vim.fs.joinpath(sb.root, 'two.txt')))
    restore_write()
    H.assert_nil(result)
    H.assert_eq(err, 'history write denied')
  end)

  H.it('validates combine_recent arguments, stack name, and unchanged entries', function()
    local sb = H.sandbox()
    local first = action.Touch(vim.fs.joinpath(sb.root, 'a.txt'))
    local second = action.Touch(vim.fs.joinpath(sb.root, 'b.txt'))
    local result, err = history.combine_recent({ first })
    H.assert_nil(result)
    H.assert_true(tostring(err):find('at least two actions', 1, true) ~= nil, tostring(err))

    result, err = history.combine_recent({ first, second }, 'sideways')
    H.assert_nil(result)
    H.assert_true(tostring(err):find("stack must be 'undo' or 'redo'", 1, true) ~= nil, tostring(err))

    history.preflight()
    result, err = history.combine_recent({ first, second })
    H.assert_nil(result)
    H.assert_eq(err, 'the recent history entries changed before they could be grouped')
  end)

  H.it('reports invalid coalesce arguments and delegates preview paths', function()
    local result, err = history.coalesce_paste_segments(nil, nil, nil)
    H.assert_nil(result)
    H.assert_true(tostring(err):find('invalid arguments', 1, true) ~= nil, tostring(err))

    local sb = H.sandbox()
    local register_dir = vim.fs.joinpath(sb.root, 'register')
    local destination = vim.fs.joinpath(sb.root, 'paste-dst')
    local paste = action.Paste(register_dir, destination, {}, {})
    write_stack(sb, 'undo.log', history.HEADER .. '\n' .. assert(action.serialize(paste)) .. '\n')
    local preview = history.preview_reverse('undo')
    H.assert_not_nil(preview, 'a paste preview is available')
    H.assert_true(preview.paths[1] == destination, 'a paste with no named entries previews its destination')

    sb = H.sandbox()
    local unpaste = action.Unpaste(register_dir, destination, {}, {})
    write_stack(sb, 'undo.log', history.HEADER .. '\n' .. assert(action.serialize(unpaste)) .. '\n')
    preview = history.preview_reverse('undo')
    H.assert_not_nil(preview, 'an unpaste preview is available')
    H.assert_true(preview.paths[1] == register_dir, 'an unpaste with no named entries previews its source')
  end)

  H.it('covers preflight_async callback and release failures', function()
    H.sandbox()
    local callbacks = {}
    local restore_acquire = H.stub(lock, 'acquire_async', function(callback)
      callback(true)
      return true
    end)
    local restore_release = H.stub(lock, 'release', function() return nil, 'async release failed' end)
    local result = history.preflight_async(
      nil,
      function(state, err) callbacks[#callbacks + 1] = { state = state, err = err } end
    )
    restore_release()
    restore_acquire()
    H.assert_true(result, 'the async preflight was scheduled')
    H.assert_eq(#callbacks, 1, 'one completion callback ran')
    H.assert_nil(callbacks[1].state)
    H.assert_eq(callbacks[1].err, 'async release failed')

    local restore_raise = H.stub(log, 'read_raw', function() error('read exploded') end)
    local restore_async = H.stub(lock, 'acquire_async', function(callback)
      callback(true)
      return true
    end)
    callbacks = {}
    result = history.preflight_async(
      nil,
      function(state, err) callbacks[#callbacks + 1] = { state = state, err = err } end
    )
    restore_async()
    restore_raise()
    H.assert_true(result, 'the raising async preflight was scheduled')
    H.assert_eq(#callbacks, 1)
    H.assert_true(tostring(callbacks[1].err):find('read exploded', 1, true) ~= nil, tostring(callbacks[1].err))
  end)

  H.it('reports apply_async lock, preflight, guard, intent, start, and execute failures', function()
    local sb = H.sandbox()
    local touch = action.Touch(vim.fs.joinpath(sb.root, 'async.txt'))
    local calls = {}
    local function callback(result, err) calls[#calls + 1] = { result = result, err = err } end

    local restore_start = H.stub(lock, 'acquire_async', function() return nil, 'lock did not start' end)
    local started, start_err = history.apply_async(touch, function() end, callback)
    restore_start()
    H.assert_nil(started)
    H.assert_eq(start_err, 'lock did not start')
    H.assert_eq(#calls, 0, 'a lock that does not start never runs the callback')

    local restore_acquire = H.stub(lock, 'acquire_async', function(cb)
      cb(nil, 'lock busy')
      return true
    end)
    local restore_release = H.stub(lock, 'release', function() return true end)
    started = history.apply_async(touch, function() end, callback)
    restore_release()
    restore_acquire()
    H.assert_true(started, 'the async acquire was scheduled')
    H.assert_eq(calls[#calls].err, 'lock busy')

    local restore_raise = H.stub(log, 'read_raw', function() error('preflight exploded') end)
    local restore_async = H.stub(lock, 'acquire_async', function(cb)
      cb(true)
      return true
    end)
    local restore_ok_release = H.stub(lock, 'release', function() return true end)
    calls = {}
    started = history.apply_async(touch, function() end, callback)
    restore_ok_release()
    restore_async()
    restore_raise()
    H.assert_true(started)
    H.assert_true(tostring(calls[#calls].err):find('preflight exploded', 1, true) ~= nil, tostring(calls[#calls].err))

    restore_async = H.stub(lock, 'acquire_async', function(cb)
      cb(true)
      return true
    end)
    restore_ok_release = H.stub(lock, 'release', function() return true end)
    calls = {}
    started = history.apply_async(touch, function() end, callback, function() return nil, 'guard denied' end)
    H.assert_true(started)
    H.assert_eq(calls[#calls].err, 'guard denied')

    local real_write = log.write_raw_atomic
    local restore_write = H.stub(log, 'write_raw_atomic', function(path, bytes)
      if tostring(path):find('transaction.json', 1, true) then return nil, 'intent denied' end
      return real_write(path, bytes)
    end)
    calls = {}
    started = history.apply_async(touch, function() end, callback)
    restore_write()
    H.assert_true(started)
    H.assert_eq(calls[#calls].err, 'intent denied')

    calls = {}
    started = history.apply_async(touch, function(_complete) error('executor exploded') end, callback)
    H.assert_true(started)
    H.assert_true(tostring(calls[#calls].err):find('executor exploded', 1, true) ~= nil, tostring(calls[#calls].err))

    calls = {}
    started = history.apply_async(touch, function(complete) complete(false, nil, 'executor failed') end, callback)
    H.assert_true(started)
    H.assert_eq(calls[#calls].err, 'executor failed')

    local restore_final_release = H.stub(lock, 'release', function() return nil, 'final release failed' end)
    calls = {}
    started = history.apply_async(touch, function(complete) complete(true, { name = 'touch' }) end, callback)
    restore_final_release()
    restore_ok_release()
    restore_async()
    H.assert_true(started)
    H.assert_nil(calls[#calls].result)
    H.assert_true(
      tostring(calls[#calls].err):find('history lock could not be released', 1, true) ~= nil,
      tostring(calls[#calls].err)
    )
  end)

  H.it('delegates the history async reversal wrapper to the reverse module', function()
    local pending = require('direct.pending')
    local restore_active = H.stub(pending, 'is_active', function() return false end)
    local result, err = history._reverse_async('undo', function() end, { pending_token = 'gone' })
    restore_active()
    H.assert_nil(result)
    H.assert_eq(err, 'pending history operation was canceled')
  end)
end)
