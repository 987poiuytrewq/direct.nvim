-- Empty-plan rendering and close behavior for the read-only save preview.

local H = require('tests.support.harness')
local plan_view = require('direct.plan_view')

local function close_callback(bufnr, lhs)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, 'n')) do
    if mapping.lhs == lhs then return mapping.callback end
  end
  return nil
end

H.describe('save plan preview and close behavior', function()
  H.it('renders an empty plan instead of an action list', function()
    local bufnr, winid = plan_view.show({ actions = {} }, nil, '/workspace')

    local text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
    H.assert_true(text:find('No filesystem actions are planned.', 1, true) ~= nil, 'the empty plan is stated')
    H.assert_true(text:find('Root: /workspace', 1, true) ~= nil, 'the preview names its root')
    vim.api.nvim_win_close(winid, true)
  end)

  H.it('close mapping deletes a hidden preview buffer when its window is gone', function()
    local bufnr, winid = plan_view.show({ actions = {} }, nil, '/workspace')
    local callback = close_callback(bufnr, 'q')
    H.assert_not_nil(callback, 'q is mapped to close the preview')
    H.assert_not_nil(close_callback(bufnr, '<Esc>'), '<Esc> is mapped to close the preview')

    vim.bo[bufnr].bufhidden = 'hide'
    vim.api.nvim_win_close(winid, true)
    H.assert_false(vim.api.nvim_win_is_valid(winid), 'the preview window is already closed')
    H.assert_true(vim.api.nvim_buf_is_valid(bufnr), 'the hidden preview buffer still exists')

    callback()

    H.assert_false(vim.api.nvim_buf_is_valid(bufnr), 'the fallback removes the orphaned preview buffer')
  end)
end)
