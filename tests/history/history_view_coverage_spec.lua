-- Branch coverage for the read-only filesystem history view.
--
-- history_view_spec covers the happy path and damaged current history. These
-- tests cover the remaining display states: legacy stacks, empty current
-- stacks, malformed records, paste path expansion, actions with no paths, and
-- recovery-journal diagnostics.

local H = require('tests.support.harness')
local action = require('direct.action.action')
local format = require('direct.history.format')
local log = require('direct.log')
local paths = require('direct.paths')
local view = require('direct.history.view')

local function history_dir(sb)
  local directory = vim.fs.joinpath(sb.data_home, 'direct', 'history')
  vim.fn.mkdir(directory, 'p')
  return directory
end

local function write_stack(sb, name, bytes)
  local path = vim.fs.joinpath(history_dir(sb), name)
  H.assert_true(log.write_raw_atomic(path, bytes), 'write ' .. name)
  return path
end

local function text_of(lines) return table.concat(lines, '\n') end

H.describe('history view display branches', function()
  H.it('expands paste destinations and their entry paths', function()
    local sb = H.sandbox()
    local destination = vim.fs.joinpath(sb.root, 'target')
    local paste = action.Paste('/register/copy', destination, { 'a.txt', 'dir' }, { 'renamed.txt', 'nested' })
    local record = assert(action.serialize(paste))
    write_stack(sb, 'undo.log', format.HEADER .. '\n' .. record .. '\n')

    local text = text_of(view.lines())

    H.assert_true(text:find(destination, 1, true) ~= nil, 'the paste destination directory is shown')
    H.assert_true(
      text:find(vim.fs.joinpath(destination, 'renamed.txt'), 1, true) ~= nil,
      'each pasted file path is shown'
    )
    H.assert_true(text:find(vim.fs.joinpath(destination, 'nested'), 1, true) ~= nil, 'each pasted tree path is shown')
  end)

  H.it('labels recognized legacy history as preserved without decoding records', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', '#direct-history-v2\nmv\t/a\t/b\n')

    local text = text_of(view.lines())

    H.assert_true(text:find('Legacy history is preserved and not displayed.', 1, true) ~= nil, 'legacy is explained')
  end)

  H.it('shows a current stack with no records as empty', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', format.HEADER .. '\n')

    local text = text_of(view.lines())

    H.assert_true(text:find('Undo stack (0)', 1, true) ~= nil, 'the empty current stack counts zero actions')
    H.assert_true(text:find('  (empty)', 1, true) ~= nil, 'the empty marker is printed')
  end)

  H.it('preserves a record that classifies as current but cannot be decoded', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', format.HEADER .. '\n')
    local classify = H.stub(
      format,
      'classify',
      function() return { state = 'current', lines = { format.HEADER, '{"op":"mv"}' } } end
    )

    local text = text_of(view.lines())

    classify()
    H.assert_true(
      text:find('History is preserved: history record is malformed', 1, true) ~= nil,
      'the bad record is reported'
    )
  end)

  H.it('reports an action that affects no displayable paths', function()
    local sb = H.sandbox()
    write_stack(sb, 'undo.log', format.HEADER .. '\n')
    local classify = H.stub(
      format,
      'classify',
      function() return { state = 'current', lines = { format.HEADER, '{"op":"batch","actions":[]}' } } end
    )
    local deserialize = H.stub(action, 'deserialize', function() return { name = 'batch', actions = {} } end)

    local text = text_of(view.lines())

    deserialize()
    classify()
    H.assert_true(text:find('     (no paths)', 1, true) ~= nil, 'a pathless action is identified instead of omitted')
  end)

  H.it('reports an unreadable recovery journal', function()
    local sb = H.sandbox()
    history_dir(sb)
    local real_read_raw = log.read_raw
    local restore = H.stub(log, 'read_raw', function(path)
      if tostring(path):find('transaction.json', 1, true) then return nil, 'EIO: journal unreadable' end
      return real_read_raw(path)
    end)

    local text = text_of(view.lines())

    restore()
    H.assert_true(
      text:find('Recovery journal unavailable: EIO: journal unreadable', 1, true) ~= nil,
      'the read error is shown'
    )
  end)

  H.it('flags a present recovery journal without replaying it', function()
    local sb = H.sandbox()
    local directory = history_dir(sb)
    H.assert_true(
      log.write_raw_atomic(vim.fs.joinpath(directory, 'transaction.json'), '{"format":"direct-history-transaction"}\n'),
      'write a transaction fixture'
    )

    local text = text_of(view.lines())

    H.assert_true(
      text:find('Recovery journal present; this view did not replay it.', 1, true) ~= nil,
      'the pending journal is called out'
    )
  end)

  H.it('reads stacks from the configured data home without creating files', function()
    local sb = H.sandbox()
    local directory = history_dir(sb)
    local before = H.ls(directory)

    view.lines()

    H.assert_eq(H.ls(directory), before, 'viewing history leaves the history directory unchanged')
    H.assert_true(paths.data_home():find(sb.data_home, 1, true) == 1, 'the sandbox data home is in use')
  end)
end)
