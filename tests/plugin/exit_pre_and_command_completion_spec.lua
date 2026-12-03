-- tests/plugin/exit_pre_and_command_completion_spec.lua -- ExitPre and command completion behavior.
local H = require('tests.support.harness')

local function exit_pre_callback()
  for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ group = 'direct', event = 'ExitPre' })) do
    if type(autocmd.callback) == 'function' then return autocmd.callback end
  end
  error('ExitPre callback is not registered')
end

H.describe('plugin: ExitPre pending-save wait', function()
  H.it('waits until the pending save queue drains', function()
    local pending = require('direct.pending')
    local state = { saves = true }
    local restore_has = H.stub(pending, 'has_saves', function() return state.saves end)
    local waited = 0
    local restore_wait = H.stub(vim, 'wait', function()
      waited = waited + 1
      state.saves = false
      return true, 0
    end)
    H.capture_messages()
    exit_pre_callback()()
    restore_wait()
    restore_has()
    H.assert_eq(waited, 1, 'the exit handler waits once for the queue')
    H.assert_notified('waiting for pending listing saves', vim.log.levels.INFO)
  end)

  H.it('explains a wait interrupted by Ctrl-C', function()
    local pending = require('direct.pending')
    local restore_has = H.stub(pending, 'has_saves', function() return true end)
    local restore_wait = H.stub(vim, 'wait', function() return nil, -2 end)
    H.capture_messages()
    exit_pre_callback()()
    restore_wait()
    restore_has()
    H.assert_notified('stopped waiting; quitting while the save continues', vim.log.levels.WARN)
  end)
end)

H.describe('plugin: command completion and usage errors', function()
  H.it('completes Git, history and trash arguments', function()
    H.sandbox()
    H.assert_eq(type(vim.fn.getcompletion('DirectGitStatus ', 'cmdline')), 'table', 'Git-status completion works')
    H.assert_eq(type(vim.fn.getcompletion('DirectGitDiff ', 'cmdline')), 'table', 'Git-diff completion works')
    H.assert_eq(type(vim.fn.getcompletion('DirectHistory ', 'cmdline')), 'table', 'history completion works')
    H.assert_eq(type(vim.fn.getcompletion('DirectTrash ', 'cmdline')), 'table', 'trash completion works')
  end)

  H.it('reports invalid history and trash subcommands', function()
    H.capture_messages()
    pcall(vim.cmd, 'DirectHistory wat')
    H.assert_notified('usage: :DirectHistory [drop [undo|redo]]', vim.log.levels.ERROR)
    pcall(vim.cmd, 'DirectTrash wat')
    H.assert_notified('usage: :DirectTrash [restore {id} [path] | empty]', vim.log.levels.ERROR)
  end)
end)
