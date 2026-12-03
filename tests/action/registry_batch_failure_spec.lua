-- tests/action/registry_batch_failure_spec.lua -- registry validation and batch rollback behavior.
local H = require('tests.support.harness')
local M = require('direct.action.action')
local registry = require('direct.action.registry')

local function run_async(action)
  local outcome
  H.assert_true(
    M.execute_async(action, function(ok, result, err) outcome = { ok = ok, result = result, err = err } end),
    'async dispatch starts'
  )
  H.assert_true(vim.wait(2000, function() return outcome ~= nil end), 'async dispatch settles')
  return outcome
end

H.describe('action registry: serializer and reversal guards', function()
  H.it('refuses undersized and non-move groups and batches', function()
    local ok, err = registry.serialize_group({ actions = {} })
    H.assert_nil(ok)
    H.assert_eq(err, 'cannot serialize group: at least two actions are required')

    ok, err = registry.serialize_group({
      actions = {
        { name = 'touch', dst = '/tmp/a' },
        { name = 'touch', dst = '/tmp/b' },
      },
    })
    H.assert_nil(ok)
    H.assert_eq(err, 'cannot serialize group: only move actions can be grouped')

    ok, err = M.serialize(M.Batch({}))
    H.assert_nil(ok)
    H.assert_eq(err, 'cannot serialize batch: at least two actions are required')
  end)

  H.it('rejects malformed JSON framing before decoding records', function()
    local cases = {
      '{"a', -- unterminated object key
      '{}',
      '{"a":1,', -- unterminated object
      '[]',
      '[1,', -- unterminated array
    }
    for _, line in ipairs(cases) do
      local action, err = M.deserialize(line)
      H.assert_nil(action, 'malformed record is refused: ' .. line)
      H.assert_true(type(err) == 'string' and err ~= '', 'a diagnostic accompanies ' .. line)
    end
  end)

  H.it('rejects unequal name arrays, tiny batches and unknown reversals', function()
    local record = '{"op":"p","src":"/tmp/a","dst":"/tmp/b","src_names":["a"],"dst_names":[]}'
    local action, err = M.deserialize(record)
    H.assert_nil(action)
    H.assert_true(tostring(err):find('name arrays must be arrays of equal length', 1, true) ~= nil, tostring(err))

    action, err = M.deserialize('{"op":"batch","actions":["{}"]}')
    H.assert_nil(action)
    H.assert_true(tostring(err):find('a batch requires at least two actions', 1, true) ~= nil, tostring(err))

    action, err = M.reverse_action({ name = 'mystery' })
    H.assert_nil(action)
    H.assert_eq(err, 'no reversal for action: mystery')
  end)
end)

H.describe('action registry: batch rollback', function()
  H.it('rolls back completed sync members when a later member fails', function()
    local sb = H.sandbox()
    local first = vim.fs.joinpath(sb.root, 'first.txt')
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'taken' })
    local batch = M.Batch({
      M.Touch(first),
      M.Touch(occupied),
    })
    local ok, err = M.execute(batch)
    H.assert_nil(ok, 'the batch fails')
    H.assert_true(tostring(err):find('destination exists', 1, true) ~= nil, tostring(err))
    H.assert_false(H.exists(sb.root, 'first.txt'), 'the completed member is rolled back')
  end)

  H.it('reports a sync rollback that cannot be planned or executed', function()
    local sb = H.sandbox()
    local first = vim.fs.joinpath(sb.root, 'first.txt')
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'taken' })
    local batch = M.Batch({
      M.Touch(first),
      M.Touch(occupied),
    })
    local restore = H.stub(registry, 'reverse_action', function() return nil, 'no reverse' end)
    local ok, err = M.execute(batch)
    restore()
    H.assert_nil(ok)
    H.assert_true(tostring(err):find('batch rollback failed: no reverse', 1, true) ~= nil, tostring(err))
  end)

  H.it('captures a raising sync member as a batch failure', function()
    local batch = M.Batch({
      { name = 'touch', _kind = 'touch', _execute = function() error('member exploded', 0) end },
      M.Touch(vim.fn.tempname()),
    })
    local ok, err = M.execute(batch)
    H.assert_nil(ok)
    H.assert_true(tostring(err):find('member exploded', 1, true) ~= nil, tostring(err))
  end)

  H.it('rolls back asynchronously and reports a failed inverse', function()
    local sb = H.sandbox()
    local first = vim.fs.joinpath(sb.root, 'first.txt')
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'taken' })
    local batch = M.Batch({
      M.Touch(first),
      M.Touch(occupied),
    })
    local original = registry.execute_async
    local restore = H.stub(registry, 'execute_async', function(action, callback)
      if action.name == 'rm' then
        callback(false, nil, 'rollback failed')
        return true
      end
      return original(action, callback)
    end)
    local outcome = run_async(batch)
    restore()
    H.assert_false(outcome.ok, 'the batch reports failure')
    H.assert_true(
      tostring(outcome.err):find('batch rollback failed: rollback failed', 1, true) ~= nil,
      tostring(outcome.err)
    )
  end)

  H.it('reports an asynchronous rollback that cannot be planned', function()
    local sb = H.sandbox()
    local first = vim.fs.joinpath(sb.root, 'first.txt')
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'taken' })
    local batch = M.Batch({
      M.Touch(first),
      M.Touch(occupied),
    })
    local restore = H.stub(registry, 'reverse_action', function() return nil, 'no async reverse' end)
    local outcome = run_async(batch)
    restore()
    H.assert_false(outcome.ok)
    H.assert_true(
      tostring(outcome.err):find('batch rollback could not be planned: no async reverse', 1, true) ~= nil,
      tostring(outcome.err)
    )
  end)

  H.it('reports an asynchronous rollback that cannot start', function()
    local sb = H.sandbox()
    local first = vim.fs.joinpath(sb.root, 'first.txt')
    local occupied = H.mkfile(sb.root, 'occupied.txt', { 'taken' })
    local batch = M.Batch({
      M.Touch(first),
      M.Touch(occupied),
    })
    local original = registry.execute_async
    local restore = H.stub(registry, 'execute_async', function(action, callback)
      if action.name == 'rm' then return nil, 'cannot start rollback' end
      return original(action, callback)
    end)
    local outcome = run_async(batch)
    restore()
    H.assert_false(outcome.ok)
    H.assert_true(
      tostring(outcome.err):find('batch rollback failed: cannot start rollback', 1, true) ~= nil,
      tostring(outcome.err)
    )
  end)

  H.it('reports a member that cannot start and completes an all-success batch', function()
    local sb = H.sandbox()
    local good = vim.fs.joinpath(sb.root, 'good.txt')
    local fake = { name = 'touch', _kind = 'touch' }
    local original = registry.execute_async
    local restore = H.stub(registry, 'execute_async', function(action, callback)
      if action == fake then return nil, 'cannot start member' end
      return original(action, callback)
    end)
    local outcome = run_async(M.Batch({ fake }))
    restore()
    H.assert_false(outcome.ok)
    H.assert_true(tostring(outcome.err):find('cannot start member', 1, true) ~= nil, tostring(outcome.err))

    local succeeded = run_async(M.Batch({ M.Touch(good), M.Touch(good .. '-second') }))
    H.assert_true(succeeded.ok, tostring(succeeded.err))
    H.assert_true(H.exists(sb.root, 'good.txt'), 'the first member ran')
  end)
end)
