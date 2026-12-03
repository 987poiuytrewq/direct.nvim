-- tests/git_status_async_spec.lua -- a slow status query never blocks listing.
local H = require('tests.support.harness')

local function git(root, ...)
  local args = { 'git', '-C', root }
  for _, part in ipairs({ ... }) do
    args[#args + 1] = part
  end
  local result = vim.system(args, { text = true }):wait()
  if result.code ~= 0 then error(result.stderr) end
  return (result.stdout or ''):gsub('[\r\n]+$', '')
end

local function init_repo(root)
  git(root, 'init', '-q')
  git(root, 'config', 'user.name', 'Direct Test')
  git(root, 'config', 'user.email', 'direct-test@example.invalid')
  H.mkfile(root, 'tracked.txt', { 'base' })
  git(root, 'add', '--all')
  git(root, 'commit', '-q', '-m', 'base')
end

local function message_count(text, needle)
  local count, start = 0, 1
  while true do
    local found = text:find(needle, start, true)
    if not found then return count end
    count, start = count + 1, found + #needle
  end
end

H.describe('asynchronous Git status', function()
  H.it('returns the listing before a hung status times out and warns only once', function()
    pcall(vim.cmd, '%bwipeout!')
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'repo')
    init_repo(root)
    local toplevel = git(root, 'rev-parse', '--show-toplevel')
    -- Every Git process is fake, so the short deadline below only ever applies
    -- to the hung status: repository discovery answers at once, and the
    -- listing itself runs no Git-ignore queries. A real Git process could
    -- outlive the deadline before status starts on a slow runner.
    require('direct.config').setup({ respect_gitignore = false, git = { timeout_ms = 50 } })

    local canonical = require('direct.paths').canonical
    local real_system = vim.system
    local status_started, status_calls, kill_calls, unexpected = false, 0, 0, {}
    H.stub(vim, 'system', function(argv, options, on_exit)
      if argv[1] ~= 'git' then return real_system(argv, options, on_exit) end
      local directory = argv[(vim.fn.index(argv, '-C') + 1) + 1]
      if vim.tbl_contains(argv, 'status') then
        -- A read that an earlier spec started before this stub can reach
        -- status here too; it hangs like ours but is not counted.
        if canonical(directory) ~= canonical(toplevel) then return { kill = function() return true end } end
        status_started = true
        status_calls = status_calls + 1
        return {
          kill = function()
            kill_calls = kill_calls + 1
            return true
          end,
        }
      end
      if vim.tbl_contains(argv, '--show-toplevel') then
        local result = directory == root and { code = 0, stdout = toplevel .. '\n', stderr = '' }
          or { code = 128, stdout = '', stderr = 'fatal: not a git repository' }
        result.signal = 0
        vim.schedule(function() on_exit(result) end)
      else
        unexpected[#unexpected + 1] = table.concat(argv, ' ')
        vim.schedule(function() on_exit({ code = 128, signal = 0, stdout = '', stderr = 'unexpected Git command' }) end)
      end
      return { kill = function() return true end }
    end)

    H.capture_messages()
    local listing = require('direct').list(root)
    H.assert_not_nil(listing, 'listing succeeds while Git status is unresolved')
    H.assert_eq(kill_calls, 0, 'the listing returns without waiting for the status timeout')
    H.assert_true(vim.tbl_contains(H.buf_lines(), 'tracked.txt'), 'ordinary entries render immediately')

    H.assert_true(
      vim.wait(2000, function() return status_started and H.messages():find('Git status timed out', 1, true) ~= nil end),
      'the timeout is reported after the listing appears'
    )
    H.assert_eq(kill_calls, 1, 'the timed-out Git process is terminated')
    H.assert_eq(message_count(H.messages(), 'Git status unavailable'), 1, 'the user is warned once for this repository')

    require('direct.buffer.buffer').refresh_git_status()
    H.assert_true(
      vim.wait(2000, function() return kill_calls == 2 end),
      'a second status request also reaches its timeout'
    )
    H.assert_eq(message_count(H.messages(), 'Git status unavailable'), 1, 'a later timeout does not repeat the warning')
    H.assert_eq(status_calls, 2, 'each status request starts one Git status process')
    H.assert_eq(unexpected, {}, 'only repository discovery and status run Git')
  end)
  H.it('keeps the previous Git colours while a refresh is pending', function()
    pcall(vim.cmd, '%bwipeout!')
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'repo')
    init_repo(root)
    H.mkfile(root, 'tracked.txt', { 'changed' })
    require('direct.config').setup({ git = { timeout_ms = 2000 } })
    local git_ns = vim.api.nvim_create_namespace('direct-listing-git-status')
    local function git_marks() return #vim.api.nvim_buf_get_extmarks(0, git_ns, 0, -1, {}) end

    H.assert_not_nil(require('direct').list(root), 'initial listing succeeds')
    H.assert_true(vim.wait(2000, function() return git_marks() > 0 end), 'Git status decorates the listing')

    local real_system = vim.system
    vim.system = function(argv, options, on_exit)
      if vim.tbl_contains(argv, 'status') then return { kill = function() return true end } end
      return real_system(argv, options, on_exit)
    end
    local ok, err = pcall(function()
      require('direct').list(root)
      H.assert_true(git_marks() > 0, 're-listing keeps colours while Git is pending')
      require('direct.buffer.buffer').refresh_git_status()
      H.assert_true(git_marks() > 0, 'refreshing keeps colours while Git is pending')
    end)
    vim.system = real_system
    require('direct.buffer.buffer').cancel_git_status()
    if not ok then error(err, 0) end
  end)
end)
