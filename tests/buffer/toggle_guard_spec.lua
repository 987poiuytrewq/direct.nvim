-- Buffer toggle refusal and rollback behavior for unsaved or unavailable listings.
-- Every refusal must preserve the listing state and never rebuild the view.
local H = require('tests.support.harness')
local buffer = require('direct.buffer.buffer')
local config = require('direct.config')
local git = require('direct.git')

local function clean_buffers() pcall(vim.cmd, '%bwipeout!') end

local function open_plain_file(sb)
  local file = H.mkfile(sb.root, 'plain.txt', { 'text' })
  vim.cmd('edit ' .. vim.fn.fnameescape(file))
  return file
end

local function listed_buffer(sb)
  config.setup({ map_default_keys = false, git = { enabled = false } })
  local ws = H.mkdir(sb.root, 'ws')
  H.mkfile(ws, 'keep.txt', { 'keep' })
  buffer.list(ws)
  return ws
end

H.describe('buffer toggle guards', function()
  H.it('toggle_hidden explains that listing state is unavailable', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.toggle_hidden()
    H.assert_nil(listed, 'the toggle is refused')
    H.assert_eq(reason, 'direct listing state is unavailable; re-list this directory')
    H.assert_notified('direct listing state is unavailable', vim.log.levels.ERROR)
  end)

  H.it('toggle_collapse refuses unsaved listing edits', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    vim.bo.modified = true
    H.capture_messages()
    local listed, reason = buffer.toggle_collapse_single_entry_directories()
    H.assert_nil(listed, 'the toggle is refused')
    H.assert_eq(reason, 'cannot toggle directory collapsing with unsaved edits; sync or discard them first')
    H.assert_notified('cannot toggle directory collapsing with unsaved edits', vim.log.levels.ERROR)
  end)

  H.it('toggle_collapse explains that listing state is unavailable', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.toggle_collapse_single_entry_directories()
    H.assert_nil(listed, 'the toggle is refused')
    H.assert_eq(reason, 'direct listing state is unavailable; re-list this directory')
  end)

  H.it('show_git_status explains that listing state is unavailable', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.show_git_status()
    H.assert_nil(listed, 'the filter is refused')
    H.assert_eq(reason, 'direct listing state is unavailable; re-list this directory')
    H.assert_notified('direct listing state is unavailable', vim.log.levels.ERROR)
  end)

  H.it('toggle_gitignore explains that listing state is unavailable', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.toggle_gitignore()
    H.assert_nil(listed, 'the toggle is refused')
    H.assert_eq(reason, 'direct listing state is unavailable; re-list this directory')
    H.assert_notified('direct listing state is unavailable', vim.log.levels.ERROR)
  end)

  H.it('toggle_git_diff validates the ref before touching the listing', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.toggle_git_diff(42)
    H.assert_nil(listed, 'the filter is refused')
    H.assert_eq(reason, 'Git ref must be a string')
    H.assert_notified('direct: Git ref must be a string', vim.log.levels.ERROR)
  end)

  H.it('toggle_git_diff refuses unsaved listing edits', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    vim.bo.modified = true
    H.capture_messages()
    local listed, reason = buffer.toggle_git_diff()
    H.assert_nil(listed, 'the filter is refused')
    H.assert_eq(reason, 'cannot change the Git-diff filter with unsaved edits; sync or discard them first')
    H.assert_notified('cannot change the Git-diff filter with unsaved edits', vim.log.levels.ERROR)
  end)

  H.it('toggle_git_diff explains that listing state is unavailable', function()
    clean_buffers()
    local sb = H.sandbox()
    open_plain_file(sb)
    H.capture_messages()
    local listed, reason = buffer.toggle_git_diff()
    H.assert_nil(listed, 'the filter is refused')
    H.assert_eq(reason, 'direct listing state is unavailable; re-list this directory')
  end)

  H.it('toggle_git_diff reports a failed comparison without changing the view', function()
    clean_buffers()
    local sb = H.sandbox()
    listed_buffer(sb)
    H.capture_messages()
    local restore = H.stub(git, 'compare_snapshot', function() return nil, 'comparison failed' end)
    local listed, reason = buffer.toggle_git_diff('main')
    restore()

    H.assert_nil(listed, 'the filter is refused')
    H.assert_eq(reason, 'comparison failed')
    H.assert_false(buffer._state_for_test(vim.api.nvim_get_current_buf()).view_git_diff_only, 'the view is unchanged')
    H.assert_notified('direct: cannot compare Git diff: comparison failed', vim.log.levels.ERROR)
  end)

  H.it('a failed rebuild restores the previous toggle state', function()
    clean_buffers()
    local sb = H.sandbox()
    listed_buffer(sb)
    local state = buffer._state_for_test(vim.api.nvim_get_current_buf())
    local before = {
      show_hidden = state.view_show_hidden,
      collapse = state.view_collapse_single_entry_directories,
      git_status = state.view_git_status_only,
      gitignore = state.view_respect_gitignore,
      git_diff = state.view_git_diff_only,
    }
    local fake_listing = { list = function() return nil, 'relist failed' end }
    local restore_restore = H.stub(buffer, 'restore', function() return fake_listing end)
    local restore_compare = H.stub(git, 'compare_snapshot', function() return { ref = 'main', entries = {} } end)

    local cases = {
      { name = 'toggle_hidden', call = function() return buffer.toggle_hidden() end },
      {
        name = 'toggle_collapse',
        call = function() return buffer.toggle_collapse_single_entry_directories() end,
      },
      { name = 'toggle_git_status', call = function() return buffer.toggle_git_status() end },
      { name = 'toggle_gitignore', call = function() return buffer.toggle_gitignore() end },
      { name = 'toggle_git_diff', call = function() return buffer.toggle_git_diff('main') end },
    }
    for _, case in ipairs(cases) do
      local listed, reason = case.call()
      H.assert_nil(listed, case.name .. ' is refused')
      H.assert_eq(reason, 'relist failed', case.name .. ' surfaces the rebuild error')
    end
    restore_compare()
    restore_restore()

    H.assert_eq(state.view_show_hidden, before.show_hidden, 'hidden-view state is restored')
    H.assert_eq(state.view_collapse_single_entry_directories, before.collapse, 'collapse state is restored')
    H.assert_eq(state.view_git_status_only, before.git_status, 'Git-status state is restored')
    H.assert_eq(state.view_respect_gitignore, before.gitignore, 'Git-ignore state is restored')
    H.assert_eq(state.view_git_diff_only, before.git_diff, 'Git-diff state is restored')
  end)
end)
