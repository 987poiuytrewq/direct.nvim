-- History reversal refusals, recovery, and asynchronous coordination.
-- The module is intentionally built from injected history/owner leaves, so these
-- tests supply a small in-memory history and assert the externally visible
-- result: returned error, notification, callback, and emitted file operations.
local H = require('tests.support.harness')
local reverse = require('direct.history.reverse')
local file_operations = require('direct.file_operations')

local HEADER = '# direct-history'

local function messages_with(messages, needle)
  for _, entry in ipairs(messages) do
    if entry.message:find(needle, 1, true) then return true end
  end
  return false
end

local function default_state()
  return {
    undo_lines = { HEADER, 'undo-record' },
    redo_lines = { HEADER },
    undo_path = 'undo.log',
    redo_path = 'redo.log',
    transaction_path = 'transaction.json',
  }
end

local function default_owner(state)
  return {
    rename_files = function() end,
    preflight_locked = function() return state end,
    copy_lines = function(lines) return vim.deepcopy(lines) end,
    commit_stacks = function() return true end,
    clear_transaction = function() return true end,
    recovery = {
      complete_move_steps = function() return true, { name = 'mv' } end,
      settle_paste_pending = function() return true end,
    },
    write_reverse_intent = function() return nil end,
    start_paste_reverse = function() return nil end,
    settle_failed_reverse = function() return true end,
    attach_unpaste_journal = function() end,
    recoverable_rename_kinds = {},
    write_paste_journal = function() return true end,
  }
end

-- make_env builds a minimal history/owner pair. Every dependency defaults to a
-- successful no-op; each test overrides only the seam that owns its branch.
local function make_env(overrides)
  overrides = overrides or {}
  local state = overrides.state or default_state()
  local messages = {}
  local history = {
    with_lock = function(callback) return callback() end,
    preflight = overrides.preflight or function() return state end,
    ui = {
      notify = function(message, level) messages[#messages + 1] = { message = message, level = level } end,
    },
    pending = overrides.pending or {},
    action = overrides.action or {},
    combine_recent = overrides.combine_recent or function() return true end,
    lock = overrides.lock or {
      acquire_async = function(callback)
        callback(true)
        return true
      end,
      release = function() return true end,
    },
    note_paste_pending = function() return true end,
    note_paste_complete = function() return true end,
    cancel_paste_pending = function() return true end,
  }

  local pending = history.pending
  pending.refuse = pending.refuse or function() return false end
  pending.begin = pending.begin or function() return true, 'token' end
  pending.finish = pending.finish or function() end
  pending.is_active = pending.is_active or function() return true end
  pending.is_pending = pending.is_pending or function() return false end

  local action = history.action
  action.deserialize = action.deserialize or function() return { name = 'mv' } end
  action.reverse = action.reverse or function() return { name = 'mv' } end
  action.serialize = action.serialize or function() return 'inverse-record' end
  action.execute = action.execute or function() return true, { name = 'mv' } end
  action.execute_async = action.execute_async
    or function(_, complete)
      complete(true, { name = 'mv' })
      return true
    end
  action.summarize = action.summarize or function() return 'Moved a.txt to b.txt' end
  action.Batch = action.Batch or function(actions) return { name = 'batch', actions = actions } end

  local owner = default_owner(state)
  for key, value in pairs(overrides.owner or {}) do
    owner[key] = value
  end

  return { history = history, owner = owner, state = state, action = action, messages = messages }
end

local function run_sync(env, which) return reverse._reverse(env.history, env.owner, which) end

local function run_async(env, which, options, callback)
  local done = { called = false }
  local record = callback or function(result, err)
    done.called = true
    done.result, done.err = result, err
  end
  local result, err = reverse._reverse_async(env.history, env.owner, which, record, options)
  return result, err, done
end

local function preflighted(state, extra)
  local options = { preflighted = true, preflight_state = state }
  for key, value in pairs(extra or {}) do
    options[key] = value
  end
  return options
end

H.describe('history reversal refusals and recovery', function()
  H.it('rejects an unknown direction after preflight', function()
    local env = make_env()
    local result, err = run_sync(env, 'sideways')
    H.assert_nil(result)
    H.assert_eq(err, 'history._reverse: expected undo or redo')
  end)

  H.it('reports a reversal that cannot be reconstructed', function()
    local env = make_env({ action = {
      reverse = function() return nil, 'cannot decode reversal' end,
    } })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_eq(err, 'cannot decode reversal')
    H.assert_true(
      messages_with(env.messages, 'Failed to undo action - cannot decode reversal'),
      'the failure is reported to the user'
    )
  end)

  H.it('reports a reversal that cannot be serialized', function()
    local env = make_env({ action = {
      serialize = function() return nil, 'cannot encode reversal' end,
    } })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_eq(err, 'cannot encode reversal')
    H.assert_true(
      messages_with(env.messages, 'cannot serialize reversal: cannot encode reversal'),
      'the serialization failure explains the failed undo'
    )
  end)

  H.it('routes a rename reversal through the async LSP preflight when clients need it', function()
    local restore_clients = H.stub(file_operations, 'clients', function() return { 'client' } end)
    local refusals = 0
    local env = make_env({
      -- The synchronous attempt passes; the delegated async attempt must be
      -- refused so the test observes the routing decision without executing.
      pending = {
        refuse = function()
          refusals = refusals + 1
          return refusals > 1
        end,
      },
      owner = {
        rename_files = function(_, files) files[1] = { oldUri = 'file:///a', newUri = 'file:///b' } end,
      },
    })
    local ok, result, err = pcall(run_sync, env, 'undo')
    restore_clients()
    if not ok then error(result, 0) end
    H.assert_nil(result)
    H.assert_eq(err, 'another direct operation is pending')
  end)

  H.it('reports execution failures with recovery and missing-source guidance', function()
    local env = make_env({
      action = {
        execute = function() return nil, 'ENOENT: source file is missing' end,
      },
      owner = {
        settle_failed_reverse = function() return false, 'recovery journal retained' end,
      },
    })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_true(err:find('ENOENT: source file is missing', 1, true) ~= nil, 'the execution error is returned')
    H.assert_true(err:find('recovery journal retained', 1, true) ~= nil, 'the recovery error is appended')
    H.assert_true(err:find(':DirectHistory drop undo', 1, true) ~= nil, 'the missing-source hint is appended')
    H.assert_true(
      messages_with(env.messages, 'Failed to undo action - Moved a.txt to b.txt'),
      'the failure is reported'
    )
  end)

  H.it('emits the completed part of a failed group reversal', function()
    local emitted = {}
    local restore_emit = H.stub(
      file_operations,
      'emit_actions',
      function(actions) emitted[#emitted + 1] = actions[1] end
    )
    local reversal = { name = 'g', _completed_actions = { { name = 'mv' } } }
    local env = make_env({
      action = {
        reverse = function() return reversal end,
        execute = function() return nil, 'group stopped midway' end,
      },
    })
    local ok, result, err = pcall(run_sync, env, 'undo')
    restore_emit()
    if not ok then error(result, 0) end
    H.assert_nil(result)
    H.assert_eq(err, 'group stopped midway')
    H.assert_eq(#emitted, 1, 'the partially applied group is emitted to buffers and LSP clients')
    H.assert_eq(emitted[1], reversal, 'the emitted reversal is the failed group')
  end)

  H.it('returns the applied reversal when the paired stack commit fails', function()
    local env = make_env({
      owner = {
        commit_stacks = function() return false, 'history disk is full' end,
      },
    })
    local result = run_sync(env, 'undo')
    H.assert_not_nil(result, 'the filesystem reversal already happened')
    H.assert_true(
      messages_with(env.messages, 'cannot write history: history disk is full'),
      'the commit failure is reported'
    )
    H.assert_true(messages_with(env.messages, 'Moved a.txt to b.txt'), 'the completed reversal is still summarized')
  end)

  H.it('refuses a batch when the stack changed before expansion', function()
    local env = make_env({
      state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } },
      action = {
        deserialize = function() return { name = 'batch', actions = {} } end,
      },
      owner = {
        preflight_locked = function() return { undo_lines = { HEADER, 'different-record' }, redo_lines = { HEADER } } end,
      },
    })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_eq(err, 'history changed before the batch operation started')
  end)

  H.it('warns when a completed batch cannot be grouped back into history', function()
    local env = make_env({
      state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } },
      action = {
        deserialize = function() return { name = 'batch', actions = {} } end,
      },
      combine_recent = function() return nil, 'entries changed' end,
    })
    local result = run_sync(env, 'undo')
    H.assert_eq(result.name, 'batch')
    H.assert_true(messages_with(env.messages, 'could not be grouped: entries changed'), 'the grouping warning is shown')
  end)

  H.it('stops a batch expansion when one member reversal fails', function()
    local calls = 0
    local batch_state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local member_state = { undo_lines = { HEADER, 'member-record' }, redo_lines = { HEADER } }
    local env = make_env({
      preflight = function()
        calls = calls + 1
        return calls == 1 and batch_state or member_state
      end,
      state = batch_state,
      action = {
        deserialize = function(record)
          if record == 'batch-record' then return { name = 'batch', actions = { { name = 'mv' } } } end
          return { name = 'mv' }
        end,
        reverse = function() return nil, 'member cannot be reversed' end,
      },
    })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_eq(err, 'member cannot be reversed')
  end)

  H.it('reports a canceled pending token before preflight', function()
    local env = make_env({ pending = { is_active = function() return false end } })
    local result, err, done = run_async(env, 'undo', { pending_token = 'canceled' })
    H.assert_nil(result)
    H.assert_eq(err, 'pending history operation was canceled')
    H.assert_true(done.called)
    H.assert_eq(done.err, 'pending history operation was canceled')
  end)

  H.it('reports a refused async preflight claim', function()
    local env = make_env({ pending = {
      begin = function() return false, 'preflight claim refused' end,
    } })
    local result, err, done = run_async(env, 'undo', {})
    H.assert_nil(result)
    H.assert_eq(err, 'preflight claim refused')
    H.assert_true(messages_with(env.messages, 'cannot undo: another operation is pending'), 'the refusal is warned')
    H.assert_eq(done.err, 'preflight claim refused')
  end)

  H.it('reports a failed preflight lock acquisition', function()
    local env = make_env({
      lock = {
        acquire_async = function(callback)
          callback(nil, 'preflight lock busy')
          return true
        end,
      },
    })
    local result, err, done = run_async(env, 'undo', {})
    H.assert_true(result, 'the async attempt started before its lock callback failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot undo: preflight lock busy'))
    H.assert_eq(done.err, 'preflight lock busy')
  end)

  H.it('reports an async preflight lock that could not start', function()
    local env =
      make_env({ lock = {
        acquire_async = function() return nil, 'preflight lock did not start' end,
      } })
    local result, err, done = run_async(env, 'undo', {})
    H.assert_nil(result)
    H.assert_eq(err, 'preflight lock did not start')
    H.assert_eq(done.err, 'preflight lock did not start')
  end)

  H.it('turns a preflight lock release failure into the preflight error', function()
    local env = make_env({
      lock = {
        acquire_async = function(callback)
          callback(true)
          return true
        end,
        release = function() return false, 'preflight release failed' end,
      },
    })
    local result, err, done = run_async(env, 'undo', {})
    H.assert_true(result, 'the async attempt started before its release callback failed')
    H.assert_nil(err)
    H.assert_eq(done.err, 'preflight release failed')
  end)

  H.it('reports a completion callback that raises', function()
    local env = make_env()
    local result, err = run_async(env, 'undo', preflighted(nil), function() error('callback exploded') end)
    H.assert_nil(result)
    H.assert_eq(err, 'history preflight state is missing')
    H.assert_true(
      messages_with(env.messages, 'completion callback failed:') and messages_with(env.messages, 'callback exploded'),
      'the callback failure is reported'
    )
  end)

  H.it('reports a missing preflighted state', function()
    local env = make_env()
    local result, err = run_async(env, 'undo', preflighted(nil))
    H.assert_nil(result)
    H.assert_eq(err, 'history preflight state is missing')
  end)

  H.it('rejects an unknown direction in the preflighted phase', function()
    local state = default_state()
    local env = make_env({ state = state })
    local result, err = run_async(env, 'sideways', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'history._reverse_async: expected undo or redo')
  end)

  H.it('reports a history change while waiting for LSP willRenameFiles', function()
    local state = default_state()
    local env = make_env({ state = state })
    local result, err, done = run_async(env, 'undo', preflighted(state, { expected_record = 'other-record' }))
    H.assert_nil(result)
    H.assert_eq(err, 'history changed while waiting for LSP willRenameFiles')
    H.assert_true(messages_with(env.messages, 'history changed while waiting for LSP willRenameFiles'))
    H.assert_eq(done.err, 'history changed while waiting for LSP willRenameFiles')
  end)

  H.it('reports a reversal that cannot be reconstructed asynchronously', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { reverse = function() return nil, 'async reversal failed' end },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'async reversal failed')
    H.assert_true(messages_with(env.messages, 'Failed to undo action - async reversal failed'))
    H.assert_eq(done.err, 'async reversal failed')
  end)

  H.it('reports a refused final pending claim', function()
    local state = default_state()
    local env = make_env({
      state = state,
      pending = {
        begin = function() return false, 'final claim refused' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'another direct operation is pending')
    H.assert_true(messages_with(env.messages, 'cannot undo: another operation is pending'))
    H.assert_eq(done.err, 'another direct operation is pending')
  end)

  H.it('reports a final pending token that was canceled after it was claimed', function()
    local state = default_state()
    local env = make_env({
      state = state,
      pending = {
        begin = function() return true, 'final-token' end,
        is_active = function() return false end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'pending history operation was canceled')
    H.assert_eq(done.err, 'pending history operation was canceled')
  end)

  H.it('reports a failed final lock acquisition', function()
    local state = default_state()
    local env = make_env({
      state = state,
      lock = {
        acquire_async = function(callback)
          callback(nil, 'final lock busy')
          return true
        end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before its final lock callback failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot undo: final lock busy'))
    H.assert_eq(done.err, 'final lock busy')
  end)

  H.it('reports a final lock that could not start', function()
    local state = default_state()
    local env = make_env({
      state = state,
      lock = {
        acquire_async = function() return nil, 'final lock did not start' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'final lock did not start')
    H.assert_eq(done.err, 'final lock did not start')
  end)

  H.it('reports a failed latest preflight after acquiring the final lock', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = {
        preflight_locked = function() return nil, 'latest state unavailable' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before its latest preflight failed')
    H.assert_nil(err)
    H.assert_eq(done.err, 'latest state unavailable')
  end)

  H.it('reports a stack change detected after the final lock', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = {
        preflight_locked = function() return { undo_lines = { HEADER, 'different-record' }, redo_lines = { HEADER } } end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before the stack change was detected')
    H.assert_nil(err)
    H.assert_eq(done.err, 'history changed while waiting for another process')
  end)

  H.it('reports a recoverable rename whose inverse cannot be serialized', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { serialize = function() return nil, 'cannot encode rename' end },
      owner = { recoverable_rename_kinds = { mv = true } },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before serialization failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot serialize reversal: cannot encode rename'))
    H.assert_eq(done.err, 'cannot encode rename')
  end)

  H.it('reports a recoverable rename whose journal cannot be written', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = {
        recoverable_rename_kinds = { mv = true },
        write_reverse_intent = function() return false, 'journal denied' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before the journal write failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot write recovery journal: journal denied'))
    H.assert_eq(done.err, 'journal denied')
  end)

  H.it('reports a paste reversal whose journal cannot be started', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { reverse = function() return { name = 'p' } end },
      owner = { start_paste_reverse = function() return false, 'paste journal denied' end },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before the paste journal failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot write recovery journal: paste journal denied'))
    H.assert_eq(done.err, 'paste journal denied')
  end)

  H.it('reports an async execution failure and its recovery error', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = {
        execute_async = function(_, complete)
          complete(false, nil, 'execute exploded')
          return true
        end,
      },
      owner = { settle_failed_reverse = function() return false, 'recovery retained' end },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before execution failed')
    local err = done.err
    H.assert_true(err:find('execute exploded', 1, true) ~= nil, 'the execution error is returned')
    H.assert_true(err:find('recovery retained', 1, true) ~= nil, 'the recovery error is appended')
    H.assert_true(messages_with(env.messages, 'Failed to undo action - Moved a.txt to b.txt'))
  end)

  H.it('emits the completed part of an async group failure', function()
    local state = default_state()
    local reversal = { name = 'g', _completed_actions = { { name = 'mv' } } }
    local emitted = {}
    local restore_emit = H.stub(
      file_operations,
      'emit_actions',
      function(actions) emitted[#emitted + 1] = actions[1] end
    )
    local env = make_env({
      state = state,
      action = {
        reverse = function() return reversal end,
        execute_async = function(_, complete)
          complete(false, nil, 'group failed')
          return true
        end,
      },
    })
    local ok, result, err, done = pcall(run_async, env, 'undo', preflighted(state))
    restore_emit()
    if not ok then error(result, 0) end
    H.assert_true(result, 'the async attempt started before the group failed')
    H.assert_nil(err)
    H.assert_eq(done.err, 'group failed')
    H.assert_eq(#emitted, 1, 'the partial group is emitted')
  end)

  H.it('treats a paste with every entry skipped as a cancellation', function()
    local state = default_state()
    local reversal = { name = 'p', renames = {} }
    local env = make_env({
      state = state,
      action = {
        reverse = function() return reversal end,
        execute_async = function(_, complete)
          complete(false, nil, nil)
          return true
        end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before every paste entry was skipped')
    H.assert_nil(err)
    H.assert_true(done.called)
    H.assert_eq(done.err, 'action failed or all paste entries were skipped')
  end)

  H.it('persists completed paste entries after a partial async reversal', function()
    local state = default_state()
    local reversal = { name = 'p', renames = {} }
    local transaction = { pending = vim.NIL, completed = { { src = 'a.txt', dst = 'b.txt' } } }
    local journal_writes = 0
    local committed
    local env = make_env({
      state = state,
      action = {
        reverse = function() return reversal end,
        serialize = function(action)
          if action == reversal and #reversal.renames > 0 then return 'paste-inverse' end
          return 'original-record'
        end,
        execute_async = function(action, complete)
          action.renames = { { src = 'a.txt', dst = 'b.txt' } }
          complete(false, { name = 'p' }, 'one entry failed')
          return true
        end,
      },
      owner = {
        start_paste_reverse = function()
          return { transaction = transaction, transaction_path = state.transaction_path }
        end,
        recovery = {
          settle_paste_pending = function() return transaction.completed end,
        },
        write_paste_journal = function()
          journal_writes = journal_writes + 1
          return true
        end,
        commit_stacks = function(_, _, _, undo, redo)
          committed = { undo = undo, redo = redo }
          return true
        end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async reversal starts')
    H.assert_nil(err)
    H.assert_true(done.called)
    H.assert_eq(done.result, reversal, 'the partially reversed paste is returned')
    H.assert_nil(done.err, 'the history transition is committed')
    H.assert_eq(journal_writes, 1, 'the completed paste journal is persisted')
    H.assert_eq(committed.undo, { HEADER }, 'undo is cleared after the reversal')
    H.assert_eq(committed.redo[#committed.redo], 'paste-inverse', 'the inverse is written to redo history')
    H.assert_true(messages_with(env.messages, 'Partially completed undo action: one entry failed'))
  end)

  H.it('reports an async inverse that cannot be serialized after execution', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = {
        execute_async = function(_, complete)
          complete(true, { name = 'mv' })
          return true
        end,
        serialize = function() return nil, 'late serialize failure' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before late serialization failed')
    H.assert_nil(err)
    H.assert_true(messages_with(env.messages, 'cannot serialize reversal: late serialize failure'))
    H.assert_eq(done.err, 'late serialize failure')
  end)

  H.it('reports an async stack commit failure while keeping the reversal result', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = { commit_stacks = function() return false, 'history disk full' end },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before its stack commit failed')
    H.assert_not_nil(done.result, 'the completed reversal is still reported')
    H.assert_eq(done.err, 'history disk full')
    H.assert_true(messages_with(env.messages, 'cannot write history: history disk full'))
  end)

  H.it('reports a completion body that raises after execution', function()
    local state = default_state()
    local restore_emit = H.stub(file_operations, 'emit_actions', function() error('emit exploded') end)
    local env = make_env({ state = state })
    local ok, result, err, done = pcall(run_async, env, 'undo', preflighted(state))
    restore_emit()
    if not ok then error(result, 0) end
    H.assert_true(result, 'the async attempt started before its completion body raised')
    H.assert_nil(err)
    H.assert_true(done.err:find('emit exploded', 1, true) ~= nil, 'the completion error is returned')
    H.assert_true(messages_with(env.messages, 'Failed to complete async undo history action'))
  end)

  H.it('reports a move-step replay that raises', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = {
        recoverable_rename_kinds = { mv = true },
        write_reverse_intent = function() return { steps = { { src = 'a', dst = 'b' } } } end,
        recovery = {
          complete_move_steps = function() error('step replay failed') end,
          settle_paste_pending = function() return true end,
        },
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before step replay raised')
    H.assert_true(done.err:find('step replay failed', 1, true) ~= nil, 'the replay error is returned')
  end)

  H.it('completes move-step replay through the recovery journal', function()
    local state = default_state()
    local env = make_env({
      state = state,
      owner = {
        recoverable_rename_kinds = { mv = true },
        write_reverse_intent = function() return { steps = { { src = 'a', dst = 'b' } } } end,
        recovery = {
          complete_move_steps = function() return true, { name = 'mv' } end,
          settle_paste_pending = function() return true end,
        },
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started through move-step replay')
    H.assert_not_nil(done.result)
  end)

  H.it('reports an async execute that raises while starting', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { execute_async = function() error('start exploded') end },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before its execute raised')
    H.assert_true(done.err:find('start exploded', 1, true) ~= nil, 'the start error is returned')
  end)

  H.it('reports an async execute that refuses to start', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { execute_async = function() return nil, 'execute did not start' end },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before its execute refused')
    H.assert_eq(done.err, 'execute did not start')
  end)

  H.it('warns when the final lock cannot be released after a successful reversal', function()
    local state = default_state()
    local env = make_env({
      state = state,
      lock = {
        acquire_async = function(callback)
          callback(true)
          return true
        end,
        release = function() return false, 'release failed' end,
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result, 'the async attempt started before the lock release failed')
    H.assert_not_nil(done.result)
    H.assert_true(messages_with(env.messages, 'could not release history lock: release failed'))
  end)

  H.it('reports a synchronous reversal whose recovery journal cannot be written', function()
    local env = make_env({
      owner = { write_reverse_intent = function() return false, 'sync journal denied' end },
    })
    local result, err = run_sync(env, 'undo')
    H.assert_nil(result)
    H.assert_eq(err, 'sync journal denied')
    H.assert_true(messages_with(env.messages, 'cannot write recovery journal: sync journal denied'))
  end)

  H.it('reports an async batch reversal that cannot be reconstructed', function()
    local state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = state,
      action = {
        deserialize = function() return { name = 'batch', actions = {} } end,
        reverse = function() return nil, 'batch reverse failed' end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state))
    H.assert_nil(result)
    H.assert_eq(err, 'batch reverse failed')
    H.assert_eq(done.err, 'batch reverse failed')
  end)

  H.it('reports an async batch that cannot be expanded', function()
    local state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = state,
      action = { deserialize = function() return { name = 'batch', actions = {} } end },
      owner = {
        preflight_locked = function() return { undo_lines = { HEADER, 'different-record' }, redo_lines = { HEADER } } end,
      },
    })
    local result, err, done = run_async(env, 'undo', preflighted(state, { skip_will = true }))
    H.assert_nil(result)
    H.assert_eq(err, 'history changed before the batch operation started')
    H.assert_eq(done.err, 'history changed before the batch operation started')
  end)

  H.it('refuses to start an async batch while a pending token is active', function()
    local state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = state,
      action = { deserialize = function() return { name = 'batch', actions = {} } end },
    })
    local result, err, done =
      run_async(env, 'undo', preflighted(state, { pending_token = 'active-token', skip_will = true }))
    H.assert_nil(result)
    H.assert_eq(err, 'cannot start a history batch while another operation is pending')
    H.assert_eq(done.err, 'cannot start a history batch while another operation is pending')
  end)

  H.it('warns when an async completed batch cannot be grouped', function()
    local state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = state,
      action = { deserialize = function() return { name = 'batch', actions = {} } end },
      combine_recent = function() return nil, 'async grouping failed' end,
    })
    local result, _, done = run_async(env, 'undo', preflighted(state, { skip_will = true }))
    H.assert_true(result)
    H.assert_eq(done.result.name, 'batch')
    H.assert_nil(done.err)
    H.assert_true(messages_with(env.messages, 'could not be grouped: async grouping failed'))
  end)

  H.it('stops an async batch when one member reversal fails', function()
    local calls = 0
    local batch_state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local member_state = { undo_lines = { HEADER, 'member-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = batch_state,
      action = {
        deserialize = function(record)
          if record == 'batch-record' then return { name = 'batch', actions = { { name = 'mv' } } } end
          return { name = 'mv' }
        end,
        serialize = function() return 'member-record' end,
        reverse = function() return nil, 'async member failed' end,
      },
      owner = {
        preflight_locked = function()
          calls = calls + 1
          return calls == 1 and batch_state or member_state
        end,
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(batch_state, { skip_will = true }))
    H.assert_true(result)
    H.assert_eq(done.err, 'async member failed')
  end)

  H.it('reports a refused async willRenameFiles claim', function()
    local restore_clients = H.stub(file_operations, 'clients', function() return { 'client' } end)
    local state = default_state()
    local env = make_env({
      state = state,
      pending = { begin = function() return false, 'lsp claim denied' end },
      owner = {
        rename_files = function(_, files) files[1] = { oldUri = 'file:///a', newUri = 'file:///b' } end,
      },
    })
    local ok, result, err, done = pcall(run_async, env, 'undo', preflighted(state))
    restore_clients()
    if not ok then error(result, 0) end
    H.assert_nil(result)
    H.assert_eq(err, 'another direct operation is pending')
    H.assert_eq(done.err, 'another direct operation is pending')
    H.assert_true(messages_with(env.messages, 'cannot undo: another operation is pending'))
  end)

  H.it('reports an async batch LSP WorkspaceEdit failure', function()
    local restore_clients = H.stub(file_operations, 'clients', function() return { 'client' } end)
    local restore_will = H.stub(
      file_operations,
      'will_rename',
      function(_, callback) callback(false, 'workspace edit failed') end
    )
    local state = { undo_lines = { HEADER, 'batch-record' }, redo_lines = { HEADER } }
    local env = make_env({
      state = state,
      action = {
        deserialize = function() return { name = 'batch', actions = {} } end,
        reverse = function() return { name = 'batch', actions = {} } end,
      },
      owner = {
        rename_files = function(_, files) files[1] = { oldUri = 'file:///a', newUri = 'file:///b' } end,
      },
    })
    local ok, result, _, done = pcall(run_async, env, 'undo', preflighted(state))
    restore_will()
    restore_clients()
    if not ok then error(result, 0) end
    H.assert_true(result)
    H.assert_eq(done.err, 'workspace edit failed')
    H.assert_true(messages_with(env.messages, 'after LSP WorkspaceEdit failure'))
  end)

  H.it('reports a paste reversal whose pending operation cannot settle', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { reverse = function() return { name = 'p' } end },
      owner = {
        start_paste_reverse = function() return { transaction = {}, transaction_path = 'transaction.json' } end,
        recovery = {
          settle_paste_pending = function() return nil, 'settle failed' end,
          complete_move_steps = function() return true, { name = 'mv' } end,
        },
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result)
    H.assert_true(done.err:find('settle failed', 1, true) ~= nil)
    H.assert_true(done.err:find('recovery journal preserved at transaction.json', 1, true) ~= nil)
    H.assert_true(messages_with(env.messages, 'settle failed'))
  end)

  H.it('reports a paste reversal whose recovery journal cannot be updated', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = { reverse = function() return { name = 'p' } end },
      owner = {
        start_paste_reverse = function() return { transaction = {}, transaction_path = 'transaction.json' } end,
        recovery = {
          settle_paste_pending = function() return {} end,
          complete_move_steps = function() return true, { name = 'mv' } end,
        },
        write_paste_journal = function() return false, 'persist failed' end,
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result)
    H.assert_eq(done.err, 'could not update paste recovery journal: persist failed')
    H.assert_true(messages_with(env.messages, 'could not update paste recovery journal: persist failed'))
  end)

  H.it('appends a failed cleanup of a paste transaction journal', function()
    local state = default_state()
    local env = make_env({
      state = state,
      action = {
        reverse = function() return { name = 'p' } end,
        execute_async = function(_, complete)
          complete(false, {}, 'paste failed')
          return true
        end,
      },
      owner = {
        start_paste_reverse = function() return { transaction = {}, transaction_path = 'transaction.json' } end,
        recovery = {
          settle_paste_pending = function() return {} end,
          complete_move_steps = function() return true, { name = 'mv' } end,
        },
        clear_transaction = function() return false, 'clear failed' end,
      },
    })
    local result, _, done = run_async(env, 'undo', preflighted(state))
    H.assert_true(result)
    H.assert_true(done.err:find('clear failed', 1, true) ~= nil, 'the cleanup failure is appended to the error')
  end)

  H.it('exports module wrappers that build and run each reversal entry point', function()
    local state = { undo_lines = { HEADER }, redo_lines = { HEADER } }
    local env = make_env({ state = state })
    H.assert_nil(reverse.undo(env.history, env.owner))
    H.assert_nil(reverse.redo(env.history, env.owner))
    H.assert_nil(reverse._reverse(env.history, env.owner, 'undo'))

    local calls = 0
    local callback = function() calls = calls + 1 end
    H.assert_nil(reverse.undo_async(env.history, env.owner, callback, preflighted(state)))
    H.assert_nil(reverse.redo_async(env.history, env.owner, callback, preflighted(state)))
    H.assert_nil(reverse._reverse_async(env.history, env.owner, 'undo', callback, preflighted(state)))
    H.assert_eq(calls, 3, 'each async wrapper finishes its callback')
  end)
end)
