-- Failure and warning branches for :checkhealth direct.
--
-- health_spec covers the healthy report and several warnings. These tests inject
-- the remaining unavailable subsystems so every diagnostic line has a stable,
-- non-mutating assertion.

local H = require('tests.support.harness')

local function health_lines()
  vim.cmd('checkhealth direct')
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
end

H.describe('health diagnostic failures', function()
  H.it('reports Git that cannot start or whose version check raises', function()
    local restore_system = H.stub(vim, 'system', function() error('spawn failed') end)
    local text = health_lines()
    restore_system()
    H.assert_true(text:find('Git could not be started:', 1, true) ~= nil, 'a spawn failure is reported')

    local restore_raise = H.stub(vim, 'system', function()
      return {
        wait = function() error('wait failed') end,
        kill = function() return true end,
      }
    end)
    text = health_lines()
    restore_raise()
    H.assert_true(text:find('Git version check timed out', 1, true) ~= nil, 'a raised wait is reported as a timeout')
  end)

  H.it('reports a nonzero Git version command', function()
    local restore = H.stub(vim, 'system', function()
      return { wait = function() return { code = 1, stderr = 'fatal: not a repo\n' } end }
    end)
    local text = health_lines()
    restore()
    H.assert_true(
      text:find('Git version check failed: fatal: not a repo', 1, true) ~= nil,
      'the failing command stderr is shown'
    )
  end)

  H.it('kills a Git version process that exceeds its timeout', function()
    local killed = false
    local restore = H.stub(vim, 'system', function()
      return {
        wait = function() return nil end,
        kill = function() killed = true end,
      }
    end)
    local text = health_lines()
    restore()
    H.assert_true(text:find('Git version check timed out', 1, true) ~= nil, 'timeout is reported')
    H.assert_true(killed, 'timed-out process is killed')
  end)

  H.it('reports an unwritable data directory and skips history', function()
    local fs = require('direct.fs')
    local restore = H.stub(fs, 'mkdirp', function() return nil, 'EACCES: permission denied' end)
    local text = health_lines()
    restore()
    H.assert_true(
      text:find('data directory is not writable: EACCES: permission denied', 1, true) ~= nil,
      'the mkdir failure is shown'
    )
    H.assert_true(
      text:find('history checks skipped because the data directory is not writable', 1, true) ~= nil,
      'history is not inspected when the directory is unwritable'
    )
  end)

  H.it('reports a write probe that cannot be cleaned up', function()
    local restore_open = H.stub(vim.uv, 'fs_open', function() return 123 end)
    local restore_close = H.stub(vim.uv, 'fs_close', function() return nil, 'close failed' end)
    local text = health_lines()
    restore_close()
    restore_open()
    H.assert_true(
      text:find('data directory write probe could not be cleaned up: close failed', 1, true) ~= nil,
      'the cleanup failure is reported'
    )
  end)

  H.it('reports an unavailable history lock', function()
    local lock = require('direct.history.lock')
    local restore = H.stub(lock, 'acquire', function() return nil, 'lock is held' end)
    local text = health_lines()
    restore()
    H.assert_true(
      text:find('history could not be inspected because its lock is unavailable: lock is held', 1, true) ~= nil,
      'the lock holder diagnostic is surfaced'
    )
  end)

  H.it('reports unreadable and legacy undo stacks', function()
    local log = require('direct.log')
    local real_read_raw = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if tostring(path):find('undo.log', 1, true) then return nil, 'EIO: unreadable' end
      return real_read_raw(path)
    end)
    local text = health_lines()
    restore()
    H.assert_true(text:find('undo.log is unreadable: EIO: unreadable', 1, true) ~= nil, 'the stack read error is shown')

    local sb = H.sandbox()
    local directory = vim.fs.joinpath(sb.data_home, 'direct', 'history')
    vim.fn.mkdir(directory, 'p')
    H.assert_true(
      require('direct.log').write_raw_atomic(vim.fs.joinpath(directory, 'undo.log'), '#direct-history-v2\nmv\t/a\t/b\n'),
      'write a legacy stack fixture'
    )
    text = health_lines()
    H.assert_true(text:find('undo.log: recognized legacy history', 1, true) ~= nil, 'legacy history is identified')
  end)

  H.it('reports the health-specific unreadable undo stack diagnostic', function()
    local log = require('direct.log')
    local real_read_raw = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if tostring(path):find('undo.log', 1, true) then return nil, 'denied', true end
      return real_read_raw(path)
    end)
    local text = health_lines()
    restore()
    H.assert_true(text:find('undo.log is unreadable: denied', 1, true) ~= nil, 'the undo read failure is reported')
  end)

  H.it('preserves legacy history without migrating it during diagnostics', function()
    local sb = H.sandbox()
    local directory = vim.fs.joinpath(sb.data_home, 'direct/history')
    vim.fn.mkdir(directory, 'p')
    local path = vim.fs.joinpath(directory, 'undo.log')
    local legacy = '#direct-history-v3\nmv\t/a\t/b\n'
    H.assert_true(require('direct.log').write_raw_atomic(path, legacy), 'write legacy stack fixture')
    local text = health_lines()
    H.assert_true(
      text:find('undo.log: recognized legacy history; it will be backed up on use', 1, true) ~= nil,
      'legacy stack is reported'
    )
    H.assert_eq(require('direct.log').read_raw(path), legacy, 'health inspection leaves legacy history unchanged')
  end)

  H.it('reports an unreadable and a damaged recovery journal', function()
    local log = require('direct.log')
    local real_read_raw = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if tostring(path):find('transaction.json', 1, true) then return nil, 'EIO: journal unreadable' end
      return real_read_raw(path)
    end)
    local text = health_lines()
    restore()
    H.assert_true(
      text:find('recovery journal is unreadable: EIO: journal unreadable', 1, true) ~= nil,
      'the journal read error is shown'
    )

    local sb = H.sandbox()
    local directory = vim.fs.joinpath(sb.data_home, 'direct', 'history')
    vim.fn.mkdir(directory, 'p')
    H.assert_true(
      require('direct.log').write_raw_atomic(vim.fs.joinpath(directory, 'transaction.json'), 'not a transaction\n'),
      'write a damaged journal fixture'
    )
    text = health_lines()
    H.assert_true(
      text:find('recovery journal is damaged and preserved for manual inspection', 1, true) ~= nil,
      'the damaged journal is preserved and reported'
    )
  end)

  H.it('reports a Neovim version below the supported floor', function()
    local real_has = vim.fn.has
    vim.fn.has = function(name)
      if name == 'nvim-0.11.7' then return 0 end
      return real_has(name)
    end
    local text = health_lines()
    vim.fn.has = real_has
    H.assert_true(text:find('is too old; 0.11.7+ is required', 1, true) ~= nil, 'the version floor is enforced')
  end)

  H.it('reports unavailable trash and register sizes', function()
    local trash = require('direct.trash')
    local register = require('direct.register')
    local restore_trash = H.stub(trash, 'size_bytes', function() return nil, 'trash scan failed' end)
    local restore_register = H.stub(register, 'size_bytes', function() return nil, 'register scan failed' end)
    local text = health_lines()
    restore_register()
    restore_trash()
    H.assert_true(
      text:find('trash size unavailable: trash scan failed', 1, true) ~= nil,
      'an unavailable trash measurement is reported'
    )
    H.assert_true(
      text:find('register size unavailable: register scan failed', 1, true) ~= nil,
      'an unavailable register measurement is reported'
    )
  end)
end)
