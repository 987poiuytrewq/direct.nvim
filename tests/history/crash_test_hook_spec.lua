-- Unit coverage for the test-only crash checkpoints. Production runs leave both
-- environment variables unset, so the hook must be a no-op. When the trace or
-- crash variable is present it appends one label per call and stops the process
-- only at an exact label match.
local H = require('tests.support.harness')
local hook = require('direct.history.crash_test_hook')

local ENV_NAMES = { 'DIRECT_TEST_CRASH_AT', 'DIRECT_TEST_CRASH_TRACE' }

local function without_crash_env(fn) H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = nil }, fn) end

H.describe('crash test hook', function()
  H.it('does nothing when neither crash environment variable is set', function()
    local sb = H.sandbox()
    local trace = vim.fs.joinpath(sb.root, 'unused.trace')
    without_crash_env(function()
      H.assert_nil(hook.checkpoint('journal.before.1'), 'the checkpoint returns nil')
      H.assert_nil(io.open(trace, 'rb'), 'no trace file is created')
    end)
  end)

  H.it('appends each label to the trace in call order', function()
    local sb = H.sandbox()
    local trace = vim.fs.joinpath(sb.root, 'crash.trace')
    H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = trace }, function()
      H.assert_nil(hook.checkpoint('journal.before.1'))
      H.assert_nil(hook.checkpoint('stack.after_undo_write.1'))
      H.assert_eq(vim.fn.readfile(trace), { 'journal.before.1', 'stack.after_undo_write.1' })
    end)
  end)

  H.it('treats an empty trace path as disabled but still honors the crash label', function()
    local exited
    local restore = H.stub(os, 'exit', function(code) exited = code end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = 'filesystem.before_stack_commit.1', DIRECT_TEST_CRASH_TRACE = '' }, function()
        H.assert_nil(hook.checkpoint('other.label'), 'a different label does not stop')
        H.assert_nil(exited, 'os.exit is untouched before the matching label')
        hook.checkpoint('filesystem.before_stack_commit.1')
        H.assert_eq(exited, 86, 'the exact matching label exits with the crash status')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
  end)

  H.it('does not stop for a label that only shares a prefix with the crash label', function()
    local exited
    local restore = H.stub(os, 'exit', function(code) exited = code end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = 'journal.before.1', DIRECT_TEST_CRASH_TRACE = nil }, function()
        hook.checkpoint('journal.before.10')
        hook.checkpoint('journal.before.')
        H.assert_nil(exited, 'crash labels require an exact match')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
  end)

  H.it('reports a trace file that cannot be opened', function()
    local restore = H.stub(io, 'open', function() return nil, 'open denied' end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = '/unused/trace' }, function()
        H.assert_error(function() hook.checkpoint('a') end, 'could not open crash-test trace: open denied')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
  end)

  H.it('reports a trace write failure and closes the file', function()
    local closed = false
    local fake = {
      write = function() return nil, 'disk full' end,
      close = function()
        closed = true
        return true
      end,
    }
    local restore = H.stub(io, 'open', function() return fake end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = '/unused/trace' }, function()
        H.assert_error(function() hook.checkpoint('a') end, 'could not write crash-test trace: disk full')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
    H.assert_true(closed, 'the partially written trace is closed')
  end)

  H.it('reports a trace flush failure', function()
    local fake = {
      write = function() return true end,
      flush = function() return nil, 'flush denied' end,
      close = function() return true end,
    }
    local restore = H.stub(io, 'open', function() return fake end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = '/unused/trace' }, function()
        H.assert_error(function() hook.checkpoint('a') end, 'could not flush crash-test trace: flush denied')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
  end)

  H.it('reports a trace close failure after a successful flush', function()
    local fake = {
      write = function() return true end,
      flush = function() return true end,
      close = function() return nil, 'close denied' end,
    }
    local restore = H.stub(io, 'open', function() return fake end)
    local ok, err = pcall(function()
      H.with_env({ DIRECT_TEST_CRASH_AT = nil, DIRECT_TEST_CRASH_TRACE = '/unused/trace' }, function()
        H.assert_error(function() hook.checkpoint('a') end, 'could not close crash-test trace: close denied')
      end)
    end)
    restore()
    if not ok then error(err, 0) end
  end)

  H.it('restores the process environment after each scoped run', function()
    local saved = {}
    for _, name in ipairs(ENV_NAMES) do
      saved[name] = vim.env[name]
    end
    without_crash_env(function() H.assert_nil(hook.checkpoint('restored')) end)
    for _, name in ipairs(ENV_NAMES) do
      H.assert_eq(vim.env[name], saved[name], name .. ' was restored')
    end
  end)
end)
