-- tests/plugin/coverage_run_paths_spec.lua -- failure paths in direct.run.
local H = require('tests.support.harness')

local function clean_buffers() pcall(vim.cmd, '%bwipeout!') end

H.describe('DirectRun failure paths', function()
  H.it('rejects an empty command before touching the listing', function()
    clean_buffers()
    H.capture_messages()
    local run = require('direct.run')
    local process, err = run.current_entry('   ')
    H.assert_nil(process, 'an empty command is refused')
    H.assert_eq(err, 'DirectRun requires a shell command', 'the diagnostic names the requirement')
    H.assert_notified('DirectRun requires a shell command', vim.log.levels.ERROR)
  end)

  H.it('reports a command-line preparation failure', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    local name = 'entry.txt'
    H.mkfile(ws, name, { 'x' })
    require('direct').list(ws)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })

    local platform = require('direct.platform')
    local restore = H.stub(platform, 'command_argv', function() return nil, nil, 'unsupported shell' end)
    local run = require('direct.run')
    local process, err = run.current_entry('echo {}')
    restore()

    H.assert_nil(process, 'no process is started')
    H.assert_eq(err, 'could not prepare shell command: unsupported shell', 'the preparation error is returned')
    H.assert_notified('could not prepare shell command: unsupported shell', vim.log.levels.ERROR)
  end)

  H.it('reports a shell start failure and cleans its command file exactly once', function()
    clean_buffers()
    local sb = H.sandbox()
    local ws = H.mkdir(sb.root, 'ws')
    local name = 'entry.txt'
    H.mkfile(ws, name, { 'x' })
    require('direct').list(ws)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })

    local platform = require('direct.platform')
    local cleaned = 0
    local restore_cleanup = H.stub(platform, 'cleanup_command', function() cleaned = cleaned + 1 end)
    local restore_system = H.stub(vim, 'system', function() error('spawn denied', 0) end)
    local run = require('direct.run')
    local process, err = run.current_entry('echo {}')
    restore_system()
    restore_cleanup()

    H.assert_nil(process, 'no process is returned')
    H.assert_eq(err, 'could not start shell command: spawn denied', 'the start error is returned')
    H.assert_eq(cleaned, 1, 'the temporary command file is cleaned once')
    H.assert_notified('could not start shell command: spawn denied', vim.log.levels.ERROR)
  end)
end)
