-- tests/filesystem/path_input_validation_spec.lua -- UTF-8 and canonical-path validation.
--
-- valid_utf8 and validate_canonical_path are the last gate before a path is
-- stored or replayed from history. These cases pin every rejection class the
-- decoder has to distinguish (overlong, surrogate, out-of-range, truncated)
-- rather than relying on replacement-character behaviour.

local H = require('tests.support.harness')
local paths = require('direct.paths')

H.describe('filesystem path input validation', function()
  H.it('valid_utf8 accepts the boundary sequences of every UTF-8 length', function()
    local valid = {
      'plain/ascii',
      '\194\128', -- U+0080, shortest two-byte form
      '\223\191', -- U+07FF, largest two-byte form
      '\224\160\128', -- U+0800, shortest three-byte form
      '\237\159\191', -- U+D7FF, last code point before surrogates
      '\238\128\128', -- U+E000, first code point after surrogates
      '\239\191\191', -- U+FFFF
      '\240\144\128\128', -- U+10000, shortest four-byte form
      '\244\143\191\191', -- U+10FFFF, largest assigned code point
      'naïve/猫/🙂',
    }
    for _, value in ipairs(valid) do
      H.assert_true(paths.valid_utf8(value), 'accepts ' .. vim.inspect(value))
    end
    H.assert_false(paths.valid_utf8(42), 'non-string input is invalid')
  end)

  H.it('valid_utf8 rejects overlong, surrogate, out-of-range, and truncated sequences', function()
    local invalid = {
      '\128', -- lone continuation byte
      '\194', -- truncated two-byte sequence
      '\194\127', -- bad continuation after a lead byte
      '\192\128', -- overlong two-byte NUL
      '\193\191', -- overlong two-byte maximum
      '\224\159\191', -- overlong three-byte sequence
      '\237\160\128', -- UTF-16 high surrogate
      '\237\191\191', -- UTF-16 low surrogate
      '\240\143\191\191', -- overlong four-byte sequence
      '\244\144\128\128', -- beyond U+10FFFF
      '\245\128\128\128', -- invalid lead byte
      '\239\191', -- truncated three-byte sequence
      '\240\144\128', -- truncated four-byte sequence
    }
    for _, value in ipairs(invalid) do
      H.assert_false(paths.valid_utf8(value), 'rejects ' .. vim.inspect(value))
    end
  end)

  H.it('validate_canonical_path requires an absolute normalized spelling', function()
    local sb = H.sandbox()
    H.assert_true(paths.validate_canonical_path(sb.root), 'the sandbox root is absolute and canonical')
    H.assert_true(paths.validate_canonical_path(sb.root .. '/child'), 'an absolute canonical child path is accepted')

    local relative, relative_err = paths.validate_canonical_path('relative/path')
    H.assert_nil(relative, 'a relative path is rejected')
    H.assert_eq(relative_err, 'path must be absolute and canonical')

    local dotdot, dotdot_err = paths.validate_canonical_path(sb.root .. '/child/../other')
    H.assert_nil(dotdot, 'a path containing dot segments is rejected')
    H.assert_eq(dotdot_err, 'path must be absolute and canonical')

    H.assert_true(
      paths.validate_canonical_path(sb.root .. '/child/'),
      'a trailing separator is tolerated because it is stripped before comparison'
    )

    local invalid, invalid_err = paths.validate_canonical_path('bad\255path')
    H.assert_nil(invalid, 'invalid UTF-8 is rejected before normalization')
    H.assert_eq(invalid_err, 'invalid UTF-8')
  end)

  H.it('validate_path rejects tabs and control characters', function()
    local tab, tab_err = paths.validate_path('with\ttab')
    H.assert_nil(tab, 'a tab would corrupt the listing grammar')
    H.assert_eq(tab_err, 'contains a tab')

    local control, control_err = paths.validate_path('with\nnewline')
    H.assert_nil(control, 'a control character is rejected')
    H.assert_eq(control_err, 'contains a control character')

    local empty, empty_err = paths.validate_path('')
    H.assert_nil(empty, 'an empty path is rejected')
    H.assert_eq(empty_err, 'invalid path')
  end)
end)
