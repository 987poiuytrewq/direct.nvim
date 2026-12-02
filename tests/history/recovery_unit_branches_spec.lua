-- Restart recovery classification and resumption behavior.
--
-- recovery.new injects every filesystem/coordinator seam, so these tests model
-- the on-disk identities directly instead of relying on crash timing. They pin
-- the ambiguous, rolled-back, and journal-write-failure branches that the
-- end-to-end crash suite reaches only under scheduler luck.

local H = require('tests.support.harness')
local recovery = require('direct.history.recovery')

local function make_env()
  local files = {}
  local notifications = {}
  local reported = {}
  local deps = {
    header = 'HEADER',
    identity_paths_equal = function(a, b) return a == b end,
    ui = {
      notify = function(message) notifications[#notifications + 1] = tostring(message) end,
      report_error = function(what, err) reported[#reported + 1] = { what = what, err = tostring(err) } end,
    },
    write_transaction = function() return true end,
    clear_transaction = function() return true end,
    commit_stacks = function() return true end,
    action = {
      fs = {
        entry_identity = function(path)
          local identity = files[path]
          return identity, identity and { type = 'file' } or nil
        end,
        same_contents = function() return true end,
        rename_noreplace = function(from, to, identity)
          files[to] = files[from] or identity
          files[from] = nil
          return true
        end,
        taken = function(path) return files[path] ~= nil end,
        rm_file = function(path)
          files[path] = nil
          return true
        end,
        rm_tree = function(path)
          files[path] = nil
          return true
        end,
      },
      Move = function(src, dst) return { src = src, dst = dst } end,
      Paste = function(src, dst, sources, destinations)
        return { name = 'p', src = src, dst = dst, sources = sources, destinations = destinations }
      end,
      deserialize = function() return { src = '/register', dst = '/target' } end,
      serialize = function() return 'serialized-paste' end,
      execute = function(move)
        files[move.dst] = files[move.src] or { inode = 1, path = move.dst }
        files[move.src] = nil
        return true
      end,
      execute_async = function(move, callback)
        files[move.dst] = files[move.src] or { inode = 1, path = move.dst }
        files[move.src] = nil
        callback(true, { name = 'mv' })
        return true
      end,
    },
  }
  return recovery.new(deps), files, deps, notifications, reported
end

local function identity(inode, path) return { inode = inode, path = path } end

local function make_env_deps()
  local env = { make_env() }
  return env[1], env[3]
end

H.describe('history recovery classification and replay', function()
  H.it('compares identities by inode, path, and nil markers', function()
    local api = make_env()
    H.assert_true(api.identities_equal(nil, vim.NIL), 'nil and vim.NIL are equivalent')
    H.assert_false(api.identities_equal(nil, identity(1, '/a')), 'a missing side differs from a present side')
    H.assert_true(api.identities_equal(identity(7, '/a'), identity(7, '/b')), 'matching inodes win over paths')
    H.assert_true(api.identities_equal({ path = '/a' }, { path = '/a' }), 'path identity is the fallback')
    H.assert_false(api.identities_equal({ path = '/a' }, { path = '/b' }), 'different fallback paths differ')
  end)

  H.it('classifies an ambiguous reverse operation', function()
    local api, files = make_env()
    files['/src'] = identity(1, '/src')
    files['/dst'] = identity(2, '/dst')
    local transaction = {
      direction = 'undo',
      source = '/src',
      destination = '/dst',
      source_identity = identity(9, '/src'),
      destination_identity = identity(9, '/dst'),
    }
    H.assert_eq(api.reverse_operation_status(transaction), 'ambiguous', 'changed identities are ambiguous')
  end)

  H.it('classifies an apply that never started or cannot be told apart', function()
    local api, files = make_env()
    local transaction = {
      direction = 'apply',
      source = vim.NIL,
      destination = '/dst',
      destination_identity = vim.NIL,
    }
    H.assert_eq(
      api.reverse_operation_status(transaction),
      'not-started',
      'an absent destination with no identity is fresh'
    )
    files['/dst'] = identity(1, '/dst')
    H.assert_eq(
      api.reverse_operation_status(transaction),
      'ambiguous',
      'an occupied destination without identity is ambiguous'
    )
  end)

  H.it('classifies staged move steps as not-started, completed, or ambiguous', function()
    local api, files = make_env()
    files['/src'] = identity(1, '/src')
    local step = { src = '/src', dst = '/dst', identity = identity(1, '/src') }
    H.assert_eq(api.move_step_status(step), 'not-started', 'source still holds the identity')
    files['/src'] = nil
    files['/dst'] = identity(1, '/src')
    H.assert_eq(api.move_step_status(step), 'completed', 'destination now holds the identity')
    files['/dst'] = identity(2, '/src')
    H.assert_eq(api.move_step_status(step), 'ambiguous', 'a stranger at the destination is ambiguous')
  end)

  H.it('refuses a grouped step whose identity is already ambiguous', function()
    local api, files, _, notifications = make_env()
    files['/src'] = identity(2, '/src')
    files['/dst'] = identity(3, '/dst')
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local result, err = api.complete_move_steps(transaction, '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('grouped move step identity is ambiguous', 1, true) ~= nil, tostring(err))
    H.assert_eq(#notifications, 0, 'ambiguity is returned without a filesystem notification')
  end)

  H.it('rolls staged steps back and reports a staging rollback failure', function()
    local api, files, deps, _, _ = make_env()
    local first = { src = '/a', dst = '/stage-a', identity = identity(1, '/a') }
    local second = { src = '/b', dst = '/stage-b', identity = identity(2, '/b') }
    files['/stage-a'] = first.identity
    files['/b'] = second.identity
    deps.action.fs.rename_noreplace = function() return nil, 'EACCES: cannot restore staging' end
    deps.action.execute = function() return nil, 'copy failed' end
    local transaction = {
      next_step = 2,
      staging_count = 2,
      kind = 'reverse',
      steps = { first, second },
    }
    local result, err = api.complete_move_steps(transaction, '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('EACCES: cannot restore staging', 1, true) ~= nil, tostring(err))
    H.assert_true(tostring(err):find('could not restore staged entry', 1, true) ~= nil, tostring(err))
  end)

  H.it('reports write failures while replaying a completed step', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.write_transaction = function() return nil, 'journal disk full' end
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local result, err = api.complete_move_steps(transaction, '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'journal disk full')
  end)

  H.it('reports a staging execute failure after a successful rollback', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.execute = function() return nil, 'move denied' end
    local transaction = {
      next_step = 1,
      staging_count = 1,
      kind = 'reverse',
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local result, err = api.complete_move_steps(transaction, '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'could not stage renames: move denied')
  end)

  H.it('reports a non-staging execute failure', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.execute = function() return nil, 'move denied' end
    local transaction = {
      next_step = 1,
      staging_count = 0,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local result, err = api.complete_move_steps(transaction, '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'grouped move step failed: move denied')
  end)

  local function run_async(api, transaction)
    local done = { finished = false }
    api.complete_move_steps_async(transaction, '/journal', function(ok, err)
      done.finished = true
      done.ok = ok
      done.err = err
    end)
    H.assert_true(vim.wait(2000, function() return done.finished end, 5), 'async step replay finished')
    return done
  end

  H.it('replays async steps and schedules the next checkpoint', function()
    local api, files = make_env()
    files['/src'] = identity(1, '/src')
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_true(done.ok, 'the whole grouped move completes')
    H.assert_eq(transaction.next_step, 2, 'the checkpoint advanced')
  end)

  H.it('reports an async step that reports success without moving', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.execute_async = function(_, callback)
      callback(true, { name = 'mv' })
      return true
    end
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_nil(done.ok)
    H.assert_true(
      tostring(done.err):find('grouped move step identity is ambiguous', 1, true) ~= nil,
      tostring(done.err)
    )
  end)

  H.it('treats an async failure whose move landed as completed', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.execute_async = function(move, callback)
      files[move.dst] = files[move.src]
      files[move.src] = nil
      callback(false, nil, 'reported after the rename')
      return true
    end
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_true(done.ok, 'the landed rename is accepted despite the error')
  end)

  H.it('reports an async staging failure with its rollback error', function()
    local api, files, deps = make_env()
    local first = { src = '/a', dst = '/stage-a', identity = identity(1, '/a') }
    local second = { src = '/b', dst = '/stage-b', identity = identity(2, '/b') }
    files['/stage-a'] = first.identity
    files['/b'] = second.identity
    deps.action.execute_async = function(_, callback)
      callback(false, nil, 'copy failed')
      return true
    end
    deps.action.fs.rename_noreplace = function() return nil, 'rollback denied' end
    local transaction = {
      next_step = 2,
      staging_count = 2,
      kind = 'reverse',
      steps = { first, second },
    }
    local done = run_async(api, transaction)
    H.assert_nil(done.ok)
    H.assert_true(tostring(done.err):find('rollback denied', 1, true) ~= nil, tostring(done.err))
  end)

  H.it('reports an async staging failure after a successful rollback', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.execute_async = function(_, callback)
      callback(false, nil, 'copy failed')
      return true
    end
    local transaction = {
      next_step = 1,
      staging_count = 1,
      kind = 'reverse',
      steps = { { src = '/src', dst = '/stage', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_nil(done.ok)
    H.assert_eq(done.err, 'could not stage renames: copy failed')
  end)

  H.it('reports an ambiguous async step before execution', function()
    local api, files = make_env()
    files['/src'] = identity(2, '/src')
    files['/dst'] = identity(3, '/dst')
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_nil(done.ok)
    H.assert_true(
      tostring(done.err):find('grouped move step identity is ambiguous', 1, true) ~= nil,
      tostring(done.err)
    )
  end)

  H.it('reports an async checkpoint write failure', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.write_transaction = function() return nil, 'checkpoint denied' end
    local transaction = {
      next_step = 1,
      steps = { { src = '/src', dst = '/dst', identity = identity(1, '/src') } },
    }
    local done = run_async(api, transaction)
    H.assert_nil(done.ok)
    H.assert_eq(done.err, 'checkpoint denied')
  end)

  H.it('builds paste stack snapshots for apply, undo, and redo', function()
    local api = make_env()
    local base = { base_undo = { 'U' }, base_redo = { 'R' }, action = 'record', direction = 'apply' }
    local undo, redo = api.paste_stack_snapshot(base, {})
    H.assert_eq(undo, { 'U' }, 'empty completion copies the undo base')
    H.assert_eq(redo, { 'R' }, 'empty completion copies the redo base')

    undo, redo = api.paste_stack_snapshot(base, { { src = 'a', dst = 'b' } })
    H.assert_eq(undo, { 'U', 'serialized-paste' }, 'apply appends the merged paste')
    H.assert_eq(redo, { 'HEADER' }, 'apply resets redo')

    undo, redo = api.paste_stack_snapshot(
      { base_undo = { 'U' }, base_redo = { 'R' }, action = 'record', direction = 'undo' },
      { { src = 'a', dst = 'b' } }
    )
    H.assert_eq(undo, {}, 'undo removes the undone paste')
    H.assert_eq(redo, { 'R', 'serialized-paste' }, 'undo appends its inverse to redo')

    undo, redo = api.paste_stack_snapshot(
      { base_undo = { 'U' }, base_redo = { 'R' }, action = 'record', direction = 'redo' },
      { { src = 'a', dst = 'b' } }
    )
    H.assert_eq(undo, { 'U', 'serialized-paste' }, 'redo appends to undo')
    H.assert_eq(redo, {}, 'redo removes the redone paste')
  end)

  H.it('reports a paste snapshot that cannot be serialized', function()
    local api, _, deps = make_env()
    deps.action.serialize = function() return nil, 'cannot encode paste' end
    local undo, redo, err = api.paste_stack_snapshot(
      { base_undo = { 'U' }, base_redo = { 'R' }, action = 'record', direction = 'apply' },
      { { src = 'a', dst = 'b' } }
    )
    H.assert_nil(undo)
    H.assert_nil(redo)
    H.assert_eq(err, 'cannot encode paste')
  end)

  H.it('settles paste pending entries only when the source identity matches', function()
    local api, files = make_env()
    files['/source'] = identity(1, '/source')
    local transaction = {
      completed = { { src = 'done', dst = 'done-out' } },
      pending = vim.NIL,
    }
    local completed = api.settle_paste_pending(transaction)
    H.assert_eq(completed, { { src = 'done', dst = 'done-out' } }, 'no pending copy returns completed pairs')

    transaction.pending = {
      src = 'a',
      dst = 'b',
      source = '/source',
      destination = '/missing',
      source_identity = identity(9, '/source'),
    }
    local nil_result, err = api.settle_paste_pending(transaction)
    H.assert_nil(nil_result, 'a changed source is refused')
    H.assert_true(tostring(err):find('paste source changed', 1, true) ~= nil, tostring(err))
  end)

  H.it('settles a pending paste with a missing or matching destination', function()
    local api, files = make_env()
    files['/source'] = identity(1, '/source')
    local transaction = {
      completed = {},
      pending = {
        src = 'a',
        dst = 'b',
        source = '/source',
        destination = '/destination',
        source_identity = identity(1, '/source'),
      },
    }
    H.assert_eq(api.settle_paste_pending(transaction), {}, 'a missing destination is not counted')

    files['/destination'] = identity(2, '/destination')
    H.assert_eq(
      api.settle_paste_pending(transaction),
      { { src = 'a', dst = 'b' } },
      'matching contents complete the pending copy'
    )
  end)

  H.it('reports an ambiguous pending paste destination', function()
    local api, files, deps = make_env()
    files['/source'] = identity(1, '/source')
    files['/destination'] = identity(2, '/destination')
    deps.action.fs.same_contents = function() return false, 'size differs' end
    local transaction = {
      completed = {},
      pending = {
        src = 'a',
        dst = 'b',
        source = '/source',
        destination = '/destination',
        source_identity = identity(1, '/source'),
      },
    }
    local result, err = api.settle_paste_pending(transaction)
    H.assert_nil(result)
    H.assert_true(tostring(err):find('size differs', 1, true) ~= nil, tostring(err))
  end)

  H.it('recovers a paste journal through clear, snapshot failure, and commit', function()
    local api, _, deps, notifications = make_env()
    local transaction = { completed = {}, pending = vim.NIL }
    H.assert_true(api.recover_paste_transaction(transaction, '/undo', '/redo', '/journal'), 'empty completion clears')
    H.assert_eq(#notifications, 0, 'clearing is quiet')

    local settle_err_api = make_env()
    local settle_transaction = {
      completed = {},
      pending = { src = 'a', dst = 'b', source = '/missing', source_identity = identity(1, '/missing') },
    }
    local result, err = settle_err_api.recover_paste_transaction(settle_transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('recovery journal preserved at /journal', 1, true) ~= nil, tostring(err))

    deps.action.serialize = function() return nil, 'snapshot failed' end
    local snapshot_transaction = {
      completed = { { src = 'a', dst = 'b' } },
      pending = vim.NIL,
      action = 'record',
      direction = 'apply',
      base_undo = { 'U' },
      base_redo = { 'R' },
    }
    result, err = api.recover_paste_transaction(snapshot_transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'snapshot failed')
  end)

  H.it('finishes an unpaste capture that is ambiguous or cannot be captured', function()
    local api, files = make_env()
    local item = { path = '/src', quarantine = '/q', identity = identity(1, '/src') }
    files['/src'] = identity(1, '/src')
    files['/q'] = identity(2, '/src')
    local transaction = { phase = 'capture', next_item = 1, items = { item } }
    local result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('Unpaste capture is ambiguous', 1, true) ~= nil, tostring(err))

    files['/q'] = nil
    transaction = { phase = 'capture', next_item = 1, items = { item } }
    api, files = make_env()
    files['/src'] = identity(1, '/src')
    local captured, capture_err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_true(captured, 'a missing quarantine is captured: ' .. tostring(capture_err))

    transaction = { phase = 'capture', next_item = 1, items = { item } }
    local deps
    api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.action.fs.rename_noreplace = function() return nil, 'capture denied' end
    result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('could not capture Unpaste entry', 1, true) ~= nil, tostring(err))
  end)

  H.it('reports unpaste journal write failures in both phases', function()
    local api, files, deps = make_env()
    files['/src'] = identity(1, '/src')
    deps.write_transaction = function() return nil, 'capture journal failed' end
    local transaction = {
      phase = 'capture',
      next_item = 1,
      items = { { path = '/src', quarantine = '/q', identity = identity(1, '/src') } },
    }
    local result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'capture journal failed')

    api, deps = make_env_deps()
    deps.write_transaction = function(_, value)
      if value.phase == 'delete' then return nil, 'phase journal failed' end
      return true
    end
    transaction = { phase = 'capture', next_item = 1, items = {} }
    result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_eq(err, 'phase journal failed')
  end)

  H.it('reports changed, mismatched, and undeletable unpaste quarantines', function()
    local api, files = make_env()
    local item = { path = '/src', quarantine = '/q', reference = '/ref', identity = identity(1, '/q'), kind = 'file' }
    files['/q'] = identity(2, '/q')
    local transaction = { phase = 'delete', next_item = 1, items = { item }, undo = {}, redo = {} }
    local result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('Unpaste quarantine identity changed', 1, true) ~= nil, tostring(err))

    local deps
    api, files, deps = make_env()
    files['/q'] = item.identity
    deps.action.fs.same_contents = function() return false, 'content differs' end
    result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('content differs', 1, true) ~= nil, tostring(err))

    api, files, deps = make_env()
    files['/q'] = item.identity
    deps.action.fs.rm_file = function() return nil, 'unlink denied' end
    deps.action.fs.taken = function() return true end
    result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_nil(result)
    H.assert_true(tostring(err):find('could not remove Unpaste quarantine', 1, true) ~= nil, tostring(err))
  end)

  H.it('deletes directory quarantines and commits the finished unpaste', function()
    local api, files, deps = make_env()
    local item =
      { path = '/src', quarantine = '/q', reference = '/ref', identity = identity(1, '/q'), kind = 'directory' }
    files['/q'] = item.identity
    local removed_directory = false
    deps.action.fs.rm_tree = function(path)
      removed_directory = true
      files[path] = nil
      return true
    end
    local transaction = { phase = 'delete', next_item = 1, items = { item }, undo = {}, redo = {} }
    local result, err = api.finish_unpaste_transaction(transaction, '/undo', '/redo', '/journal')
    H.assert_true(result, 'the directory quarantine is removed and stacks commit: ' .. tostring(err))
    H.assert_true(removed_directory, 'directories use the tree remover')
    H.assert_eq(transaction.next_item, 2, 'the journal advanced past the item')
  end)
end)
