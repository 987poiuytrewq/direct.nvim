-- tests/plugin/coverage_health_paths_spec.lua -- diagnostic failure paths.
local H = require('tests.support.harness')

local function health_text()
  pcall(vim.cmd, '%bwipeout!')
  vim.cmd('checkhealth direct')
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
end

H.describe('health: Git diagnostics', function()
  H.it('warns when Git cannot be started', function()
    H.sandbox()
    local restore = H.stub(vim, 'system', function() return nil end)
    local text = health_text()
    restore()
    H.assert_true(text:find('Git could not be started:', 1, true) ~= nil, text)
  end)

  H.it('kills and warns about a timed-out Git version check', function()
    H.sandbox()
    local killed = false
    local restore = H.stub(vim, 'system', function()
      return {
        wait = function() return nil end,
        kill = function() killed = true end,
      }
    end)
    local text = health_text()
    restore()
    H.assert_true(text:find('Git version check timed out', 1, true) ~= nil, text)
    H.assert_true(killed, 'the timed-out process is killed')
  end)

  H.it('reports a nonzero Git version check', function()
    H.sandbox()
    local restore = H.stub(vim, 'system', function()
      return {
        wait = function() return { code = 1, stderr = 'fatal: no git\n' } end,
        kill = function() end,
      }
    end)
    local text = health_text()
    restore()
    H.assert_true(text:find('Git version check failed: fatal: no git', 1, true) ~= nil, text)
  end)
end)

H.describe('health: data directory and history diagnostics', function()
  H.it('reports an unwritable data directory and skips history', function()
    H.sandbox()
    local fs = require('direct.fs')
    local restore = H.stub(fs, 'mkdirp', function() return nil, 'denied' end)
    local text = health_text()
    restore()
    H.assert_true(text:find('data directory is not writable: denied', 1, true) ~= nil, text)
    H.assert_true(text:find('history checks skipped because the data directory is not writable', 1, true) ~= nil, text)
  end)

  H.it('reports a write probe that cannot be cleaned up', function()
    H.sandbox()
    local restore = H.stub(vim.uv, 'fs_unlink', function() return nil, 'denied' end)
    local text = health_text()
    restore()
    H.assert_true(text:find('data directory write probe could not be cleaned up: denied', 1, true) ~= nil, text)
  end)

  H.it('reports an unavailable history lock', function()
    H.sandbox()
    local lock = require('direct.history.lock')
    local restore = H.stub(lock, 'acquire', function() return nil, 'busy' end)
    local text = health_text()
    restore()
    H.assert_true(
      text:find('history could not be inspected because its lock is unavailable: busy', 1, true) ~= nil,
      text
    )
  end)

  H.it('reports an unreadable undo stack', function()
    H.sandbox()
    local log = require('direct.log')
    local original = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if path:sub(-8) == 'undo.log' then return nil, 'denied', true end
      return original(path)
    end)
    local text = health_text()
    restore()
    H.assert_true(text:find('undo.log is unreadable: denied', 1, true) ~= nil, text)
  end)

  H.it('recognises legacy history without migrating it', function()
    local sb = H.sandbox()
    local history_dir = vim.fs.joinpath(sb.data_home, 'direct/history')
    vim.fn.mkdir(history_dir, 'p')
    H.assert_true(
      require('direct.log').write_raw_atomic(
        vim.fs.joinpath(history_dir, 'undo.log'),
        '#direct-history-v3\nmv\t/a\t/b\n'
      ),
      'write legacy history'
    )

    local text = health_text()
    H.assert_true(text:find('undo.log: recognized legacy history; it will be backed up on use', 1, true) ~= nil, text)
  end)

  H.it('reports a damaged recovery journal', function()
    local sb = H.sandbox()
    local history_dir = vim.fs.joinpath(sb.data_home, 'direct/history')
    vim.fn.mkdir(history_dir, 'p')
    H.assert_true(
      require('direct.log').write_raw_atomic(vim.fs.joinpath(history_dir, 'transaction.json'), 'not-json\n'),
      'write a damaged journal'
    )

    local text = health_text()
    H.assert_true(text:find('recovery journal is damaged and preserved for manual inspection', 1, true) ~= nil, text)
  end)

  H.it('reports an unreadable recovery journal', function()
    H.sandbox()
    local log = require('direct.log')
    local original = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if path:sub(-16) == 'transaction.json' then return nil, 'denied', true end
      return original(path)
    end)
    local text = health_text()
    restore()
    H.assert_true(text:find('recovery journal is unreadable: denied', 1, true) ~= nil, text)
  end)
end)

H.describe('health: version and storage diagnostics', function()
  H.it('reports an unsupported Neovim version', function()
    H.sandbox()
    local original = vim.fn.has
    local restore = H.stub(vim.fn, 'has', function(feature)
      if feature == 'nvim-0.11.7' then return 0 end
      return original(feature)
    end)
    local text = health_text()
    restore()
    H.assert_true(text:find('is too old; 0.11.7+ is required', 1, true) ~= nil, text)
  end)

  H.it('reports unavailable trash and register sizes', function()
    H.sandbox()
    local trash = require('direct.trash')
    local register = require('direct.register')
    local restore_trash = H.stub(trash, 'size_bytes', function() return nil, 'trash failed' end)
    local restore_register = H.stub(register, 'size_bytes', function() return nil, 'register failed' end)
    local text = health_text()
    restore_register()
    restore_trash()
    H.assert_true(text:find('trash size unavailable: trash failed', 1, true) ~= nil, text)
    H.assert_true(text:find('register size unavailable: register failed', 1, true) ~= nil, text)
  end)
end)
