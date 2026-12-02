-- tests/history/history_display_format_spec.lua -- legacy format classification and history display.
local H = require('tests.support.harness')

local function write_history(sb, name, bytes)
  local history_dir = vim.fs.joinpath(sb.data_home, 'direct/history')
  vim.fn.mkdir(history_dir, 'p')
  local path = vim.fs.joinpath(history_dir, name)
  H.assert_true(require('direct.log').write_raw_atomic(path, bytes), 'write ' .. name)
  return path
end

H.describe('history format: legacy paste names', function()
  H.it('validates unambiguous legacy paste and unpaste names', function()
    local format = require('direct.history.format')
    local valid = '#direct-history-v3\np\t/reg\t/dst\tsrc.txt\tdst.txt\nup\t/dst\t/reg\tdst.txt\tsrc.txt\n'
    local result = format.classify(valid, true)
    H.assert_eq(result.state, 'legacy', 'nonempty unambiguous names are recognized')
    H.assert_true(result.legacy, 'the record keeps its backup marker')

    for _, bad in ipairs({
      'p\t/reg\t/dst\ta b\tc\n',
      'p\t/reg\t/dst\t.\tc\n',
      'p\t/reg\t/dst\t..\tc\n',
      'p\t/reg\t/dst\ta/b\tc\n',
    }) do
      H.assert_eq(
        format.classify('#direct-history-v3\n' .. bad, true).state,
        'preserve',
        'ambiguous legacy name is preserved: ' .. vim.inspect(bad)
      )
    end
  end)
end)

H.describe('history view: pasted paths and preserved stacks', function()
  H.it('shows paths for paste and unpaste records', function()
    local sb = H.sandbox()
    local action = require('direct.action.action')
    local reg = vim.fs.joinpath(sb.root, 'reg')
    local dst = vim.fs.joinpath(sb.root, 'dst')
    local paste = assert(action.serialize(action.Paste(reg, dst, { 'a.txt' }, { 'b.txt' })))
    local unpaste = assert(action.serialize(action.Unpaste(dst, reg, { 'b.txt' }, { 'a.txt' })))
    write_history(sb, 'undo.log', require('direct.history.history').HEADER .. '\n' .. paste .. '\n' .. unpaste .. '\n')

    local text = table.concat(require('direct.history.view').lines(), '\n')
    H.assert_true(text:find(vim.fs.joinpath(dst, 'b.txt'), 1, true) ~= nil, 'paste target is listed')
    H.assert_true(text:find(vim.fs.joinpath(reg, 'a.txt'), 1, true) ~= nil, 'unpaste source is listed')
    H.assert_true(text:find(vim.fs.joinpath(dst, 'b.txt'), 1, true) ~= nil, 'unpaste destination pair is listed')
  end)

  H.it('labels legacy history and an empty current stack', function()
    local sb = H.sandbox()
    write_history(sb, 'undo.log', '#direct-history-v3\nmv\t/a\t/b\n')
    write_history(sb, 'redo.log', require('direct.history.history').HEADER .. '\n')

    local text = table.concat(require('direct.history.view').lines(), '\n')
    H.assert_true(text:find('Legacy history is preserved and not displayed.', 1, true) ~= nil, 'legacy is labelled')
    H.assert_true(text:find('Redo stack (0)', 1, true) ~= nil, 'header-only redo is current but empty')
  end)

  H.it('reports an unreadable and a present recovery journal', function()
    local sb = H.sandbox()
    local history_dir = vim.fs.joinpath(sb.data_home, 'direct/history')
    vim.fn.mkdir(vim.fs.joinpath(history_dir, 'transaction.json'), 'p')

    local text = table.concat(require('direct.history.view').lines(), '\n')
    H.assert_true(text:find('Recovery journal unavailable:', 1, true) ~= nil, 'a non-file journal is reported')
  end)

  H.it('reports a present recovery journal without replaying it', function()
    local sb = H.sandbox()
    write_history(sb, 'transaction.json', '{"format":"direct-paste"}\n')

    local text = table.concat(require('direct.history.view').lines(), '\n')
    H.assert_true(
      text:find('Recovery journal present; this view did not replay it.', 1, true) ~= nil,
      'the journal is only announced'
    )
  end)

  H.it('preserves a current record that cannot be decoded and an action without paths', function()
    local sb = H.sandbox()
    write_history(sb, 'undo.log', require('direct.history.history').HEADER .. '\n{"op":"touch"}\n')

    local action = require('direct.action.action')
    local format = require('direct.history.format')
    local restore_classify = H.stub(
      format,
      'classify',
      function() return { state = 'current', lines = { require('direct.history.history').HEADER, 'synthetic' } } end
    )
    local restore_deserialize = H.stub(action, 'deserialize', function() return { name = 'mystery' } end)

    local text = table.concat(require('direct.history.view').lines(), '\n')
    restore_deserialize()

    restore_deserialize = H.stub(action, 'deserialize', function() return nil, 'bad record' end)
    local damaged = table.concat(require('direct.history.view').lines(), '\n')
    restore_deserialize()
    restore_classify()

    H.assert_true(text:find('unknown action', 1, true) ~= nil or text:find('no paths', 1, true) ~= nil, text)
    H.assert_true(damaged:find('history record is malformed', 1, true) ~= nil, damaged)
  end)
end)
