-- The scene for the social preview, run after demo/init.lua by
-- social-preview.sh. It edits the demo project's listing as a user would,
-- typing keys: it expands two folders, renames files with cw and :s, deletes
-- one and adds one. Then it types :w without pressing Enter, so the picture
-- shows the edits about to be saved.
--
-- With DIRECT_PREVIEW_SAVE=1 (social-preview.sh --check) it presses Enter
-- too, so the check can confirm that the save the picture shows succeeds.
--
-- When the scene is over it writes "ok <pid>" to $DIRECT_PREVIEW_DONE, or
-- "error: <message>" if a step failed.

local done_file = assert(vim.env.DIRECT_PREVIEW_DONE, 'DIRECT_PREVIEW_DONE is not set')
local save = vim.env.DIRECT_PREVIEW_SAVE == '1'

local function finish(text)
  local file = assert(io.open(done_file, 'w'))
  file:write(text, '\n')
  file:close()
end

local function fail(message)
  finish('error: ' .. tostring(message):gsub('\n', ' '))
  vim.cmd('cquit 1')
end

local function is_listing() return vim.bo.filetype == require('direct.constants').FILETYPE end

local function busy()
  local ok, pending = pcall(require, 'direct.pending')
  return ok and pending.is_pending()
end

-- Wait until the listing is idle, then run `next`.
local function settle(next, tries)
  tries = tries or 0
  if tries > 200 then return fail('timed out waiting for the listing') end
  if not is_listing() or busy() then
    return vim.defer_fn(function() settle(next, tries + 1) end, 50)
  end
  -- Give asynchronous decorations (icons, Git status) a moment to land.
  vim.defer_fn(next, 300)
end

local function keys(text) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(text, true, false, true), 'mtx', false) end

local function on_row(pattern, text)
  vim.fn.cursor(1, 1)
  if vim.fn.search(pattern, 'cW') == 0 then error('no row matches ' .. pattern) end
  keys(text)
end

-- Each step runs once the listing has settled after the one before.
local steps = {
  -- Expand two folders in place, so the edits span a tree.
  function() on_row([[\<tests/]], 'zo') end,
  function() on_row([[\<lua/my-plugin/]], 'zo') end,
  -- Rename one file with cw, and three at once with :s.
  function() on_row([[\<utils\.lua]], 'cwstrings<Esc>') end,
  function() keys(':%s/_test/_spec/<CR>') end,
  -- Delete a file: :w moves it to the trash.
  function() on_row([[\<scratch\.txt]], 'dd') end,
  -- Create a file by adding a line.
  function() keys('GoCHANGELOG.md<Esc>') end,
  function()
    if save then
      keys(':w<CR>')
    else
      -- Type :w but leave it on the command line.
      vim.api.nvim_feedkeys(':w', 'n', false)
    end
  end,
}

local function run(index)
  if index > #steps then
    if save then
      return settle(function()
        if vim.bo.modified then return fail('the listing is still modified after :w') end
        finish('ok ' .. vim.fn.getpid())
        vim.cmd('qall!')
      end)
    end
    return vim.defer_fn(function()
      vim.cmd.redraw()
      finish('ok ' .. vim.fn.getpid())
    end, 500)
  end
  settle(function()
    local ok, err = pcall(steps[index])
    if not ok then return fail(err) end
    run(index + 1)
  end)
end

vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function() run(1) end,
})
