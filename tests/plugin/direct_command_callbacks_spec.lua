-- ExitPre and user-command callback behavior registered by plugin/direct.lua.
--
-- The command surface itself is asserted in entry_spec; this spec drives the
-- callbacks and completion adapters so their delegation and error handling are
-- exercised rather than only inspected.

local H = require('tests.support.harness')

H.describe('plugin direct command callbacks', function()
  H.it('ExitPre waits for pending saves and can stop after an interrupted wait', function()
    local pending = require('direct.pending')
    local messages = {}
    local restore_notify = H.stub(vim, 'notify', function(message)
      messages[#messages + 1] = tostring(message)
      return true
    end)
    local saves, waits = true, 0
    local restore_has_saves = H.stub(pending, 'has_saves', function() return saves end)
    local restore_wait = H.stub(vim, 'wait', function()
      waits = waits + 1
      saves = false
      return true
    end)

    vim.api.nvim_exec_autocmds('ExitPre', { group = 'direct' })

    restore_wait()
    restore_has_saves()
    restore_notify()
    H.assert_eq(waits, 1, 'ExitPre waits once for the pending save')
    H.assert_true(
      table.concat(messages, '\n'):find('waiting for pending listing saves', 1, true) ~= nil,
      'the user is told why exit is delayed'
    )
  end)

  H.it('ExitPre reports an interrupted wait and leaves the save running', function()
    local pending = require('direct.pending')
    local messages = {}
    local restore_notify = H.stub(vim, 'notify', function(message)
      messages[#messages + 1] = tostring(message)
      return true
    end)
    local restore_has_saves = H.stub(pending, 'has_saves', function() return true end)
    local restore_wait = H.stub(vim, 'wait', function() return nil, -2 end)

    vim.api.nvim_exec_autocmds('ExitPre', { group = 'direct' })

    restore_wait()
    restore_has_saves()
    restore_notify()
    H.assert_true(
      table.concat(messages, '\n'):find('quitting while the save continues', 1, true) ~= nil,
      'the interrupted wait is reported without claiming the save finished'
    )
  end)

  H.it('ExitPre returns immediately when no save is pending', function()
    local pending = require('direct.pending')
    local waits = 0
    local restore_has_saves = H.stub(pending, 'has_saves', function() return false end)
    local restore_wait = H.stub(vim, 'wait', function()
      waits = waits + 1
      return true
    end)

    vim.api.nvim_exec_autocmds('ExitPre', { group = 'direct' })

    restore_wait()
    restore_has_saves()
    H.assert_eq(waits, 0, 'a clean exit never enters the wait loop')
  end)

  H.it(':DirectHistory delegates to the view, drop, and usage paths', function()
    local view = require('direct.history.view')
    local history = require('direct.history.history')
    local shown, drops = 0, {}
    local restore_show = H.stub(view, 'show', function()
      shown = shown + 1
      return 1
    end)
    local restore_drop = H.stub(history, 'drop_top', function(which)
      drops[#drops + 1] = which
      return true
    end)

    vim.cmd('DirectHistory')
    vim.cmd('DirectHistory drop')
    vim.cmd('DirectHistory drop redo')

    restore_drop()
    restore_show()
    H.assert_eq(shown, 1, ':DirectHistory alone opens the view')
    H.assert_eq(drops, { 'undo', 'redo' }, 'drop defaults to undo and accepts redo')
  end)

  H.it(':DirectHistory reports a refused drop and an unknown subcommand', function()
    local history = require('direct.history.history')
    local ui = require('direct.ui')
    local notifications = {}
    local restore_drop = H.stub(history, 'drop_top', function() return nil, 'stack is empty' end)
    local restore_notify = H.stub(
      ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    vim.cmd('DirectHistory drop')
    vim.cmd('DirectHistory sideways')

    restore_notify()
    restore_drop()
    local text = table.concat(notifications, '\n')
    H.assert_true(text:find('direct: stack is empty', 1, true) ~= nil, 'the drop refusal is reported')
    H.assert_true(text:find('usage: :DirectHistory', 1, true) ~= nil, 'an unknown subcommand explains the usage')
  end)

  H.it(':DirectTrash dispatches list, restore, empty, and usage', function()
    local direct = require('direct')
    local calls = {}
    local restore_list = H.stub(direct, 'trash_list', function() calls[#calls + 1] = 'list' end)
    local restore_restore = H.stub(
      direct,
      'trash_restore',
      function(id, path, bang) calls[#calls + 1] = 'restore:' .. id .. ':' .. tostring(path) .. ':' .. tostring(bang) end
    )
    local restore_empty = H.stub(
      direct,
      'trash_empty',
      function(bang) calls[#calls + 1] = 'empty:' .. tostring(bang) end
    )

    vim.cmd('DirectTrash')
    vim.cmd('DirectTrash restore entry-1')
    vim.cmd('DirectTrash restore entry-1 chosen')
    vim.cmd('DirectTrash! empty')

    restore_empty()
    restore_restore()
    restore_list()
    H.assert_eq(calls, { 'list', 'restore:entry-1:nil:false', 'restore:entry-1:chosen:false', 'empty:true' })
  end)

  H.it(':DirectTrash explains usage for an unknown operation', function()
    local ui = require('direct.ui')
    local notifications = {}
    local restore_notify = H.stub(
      ui,
      'notify',
      function(message) notifications[#notifications + 1] = tostring(message) end
    )

    vim.cmd('DirectTrash frobnicate')

    restore_notify()
    H.assert_true(
      table.concat(notifications, '\n'):find('usage: :DirectTrash', 1, true) ~= nil,
      'the trash usage line is reported'
    )
  end)

  H.it(':DirectSync ignores only the pending refusal and surfaces other failures', function()
    local direct = require('direct')
    local restore_pending = H.stub(direct, 'sync', function() return nil, 'another direct operation is pending' end)
    H.assert_true(pcall(vim.cmd, 'DirectSync'), 'a pending refusal is not raised')

    local restore_failure = H.stub(direct, 'sync', function() return nil, 'cannot sync: disk full' end)
    local ok, err = pcall(vim.cmd, 'DirectSync')
    restore_failure()

    local restore_success = H.stub(direct, 'sync', function(callback)
      callback()
      return true
    end)
    H.assert_true(pcall(vim.cmd, 'DirectSync'), 'a successful sync is quiet')
    restore_success()
    restore_pending()
    H.assert_false(ok, 'a real sync failure is raised')
    H.assert_true(tostring(err):find('cannot sync: disk full', 1, true) ~= nil, tostring(err))
  end)

  H.it('command completion adapters delegate to their modules', function()
    local git_commands = require('direct.git_commands')
    local history = require('direct.history.history')
    local trash = require('direct.trash')
    local restore_status = H.stub(git_commands, 'complete_status', function() return { 'status-choice' } end)
    local restore_diff = H.stub(git_commands, 'complete_diff', function() return { 'diff-choice' } end)
    local restore_history = H.stub(history, 'complete_history', function() return { 'history-choice' } end)
    local restore_trash = H.stub(trash, 'complete', function() return { 'trash-choice' } end)

    local status = vim.fn.getcompletion('DirectGitStatus ', 'cmdline')
    local diff = vim.fn.getcompletion('DirectGitDiff ', 'cmdline')
    local history_completion = vim.fn.getcompletion('DirectHistory ', 'cmdline')
    local trash_completion = vim.fn.getcompletion('DirectTrash ', 'cmdline')

    restore_trash()
    restore_history()
    restore_diff()
    restore_status()
    H.assert_eq(status, { 'status-choice' }, 'DirectGitStatus forwards its completion')
    H.assert_eq(diff, { 'diff-choice' }, 'DirectGitDiff forwards its completion')
    H.assert_eq(history_completion, { 'history-choice' }, 'DirectHistory forwards its completion')
    H.assert_eq(trash_completion, { 'trash-choice' }, 'DirectTrash forwards its completion')
  end)

  H.it(':DirectList and :DirectListBuffer forward the bang', function()
    local direct = require('direct')
    local calls = {}
    local restore_list = H.stub(
      direct,
      'list',
      function(path, opts) calls[#calls + 1] = { 'list', path, opts and opts.discard } end
    )
    local restore_buffer = H.stub(
      direct,
      'list_buffer',
      function(opts) calls[#calls + 1] = { 'buffer', opts and opts.discard } end
    )
    local restore_cwd = H.stub(
      direct,
      'list_cwd',
      function(opts) calls[#calls + 1] = { 'cwd', opts and opts.discard } end
    )

    vim.cmd('DirectList! /tmp')
    vim.cmd('DirectListBuffer!')
    vim.cmd('DirectListCwd!')

    restore_cwd()
    restore_buffer()
    restore_list()
    H.assert_eq(calls, {
      { 'list', '/tmp', true },
      { 'buffer', true },
      { 'cwd', true },
    })
  end)

  H.it('the remaining no-argument commands delegate to the public API', function()
    local direct = require('direct')
    local seen = {}
    local names = {
      'fold_all',
      'unfold_all',
      'toggle_hidden',
      'toggle_collapse_single_entry_directories',
      'toggle_git_status',
      'toggle_gitignore',
      'next_change',
      'previous_change',
      'next_file',
      'previous_file',
      'undo',
      'redo',
      'reset_history',
      'restore_git',
    }
    local restores = {}
    for _, name in ipairs(names) do
      restores[#restores + 1] = H.stub(direct, name, function() seen[#seen + 1] = name end)
    end
    local commands = {
      { 'DirectFoldAll', 'fold_all' },
      { 'DirectUnfoldAll', 'unfold_all' },
      { 'DirectToggleHidden', 'toggle_hidden' },
      { 'DirectToggleDirectoryCollapse', 'toggle_collapse_single_entry_directories' },
      { 'DirectToggleGitStatus', 'toggle_git_status' },
      { 'DirectToggleGitIgnore', 'toggle_gitignore' },
      { 'DirectNextChange', 'next_change' },
      { 'DirectPreviousChange', 'previous_change' },
      { 'DirectNextFile', 'next_file' },
      { 'DirectPreviousFile', 'previous_file' },
      { 'DirectUndo', 'undo' },
      { 'DirectRedo', 'redo' },
      { 'DirectHistoryReset', 'reset_history' },
      { 'DirectGitRestore', 'restore_git' },
    }
    for _, command in ipairs(commands) do
      vim.cmd(command[1])
    end
    for index = #restores, 1, -1 do
      restores[index]()
    end
    local expected = {}
    for _, command in ipairs(commands) do
      expected[#expected + 1] = command[2]
    end
    H.assert_eq(seen, expected, 'each command calls exactly its public API entry point')
  end)

  H.it(':DirectYank, :DirectPaste, :DirectPasteAs, :DirectRun, and :DirectGit forward arguments', function()
    local direct = require('direct')
    local calls = {}
    local restore_yank = H.stub(direct, 'yank', function(first, last) calls[#calls + 1] = { 'yank', first, last } end)
    local restore_paste = H.stub(direct, 'paste', function(arg) calls[#calls + 1] = { 'paste', arg } end)
    local restore_as = H.stub(direct, 'paste_as', function(arg) calls[#calls + 1] = { 'paste_as', arg } end)
    local restore_run = H.stub(direct, 'run', function(arg) calls[#calls + 1] = { 'run', arg } end)
    local restore_git = H.stub(direct, 'git', function(arg) calls[#calls + 1] = { 'git', arg } end)

    vim.cmd('1DirectYank')
    vim.cmd('DirectPaste .')
    vim.cmd('DirectPasteAs named.txt')
    vim.cmd('DirectRun echo {}')
    vim.cmd('DirectGit status')

    restore_git()
    restore_run()
    restore_as()
    restore_paste()
    restore_yank()
    H.assert_eq(calls[1], { 'yank', 1, 1 }, 'DirectYank forwards the range')
    H.assert_eq(calls[2], { 'paste', '.' }, 'DirectPaste forwards its optional argument')
    H.assert_eq(calls[3], { 'paste_as', 'named.txt' }, 'DirectPasteAs forwards its name')
    H.assert_eq(calls[4], { 'run', 'echo {}' }, 'DirectRun forwards the command')
    H.assert_eq(calls[5], { 'git', 'status' }, 'DirectGit forwards the Git command')
  end)
end)
