-- Trash sidecar refusal and reservation behavior.
--
-- trash_spec covers the normal write/recover flow. These tests pin the
-- fail-closed checks around an existing sidecar so a damaged or foreign file
-- can never be silently overwritten.

local H = require('tests.support.harness')
local log = require('direct.log')
local metadata = require('direct.trash.metadata')
local paths = require('direct.paths')

local function ensure_parent(path) vim.fn.mkdir(vim.fs.dirname(path), 'p') end

local function write_json(path, value)
  ensure_parent(path)
  H.assert_true(log.write_raw_atomic(path, vim.json.encode(value) .. '\n'), 'write sidecar fixture')
end

local function read_json(path)
  local bytes = log.read_raw(path)
  return vim.json.decode(bytes)
end

H.describe('trash metadata existing sidecar guards', function()
  H.it('refuses to overwrite a sidecar that is not a valid reservation', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'original.txt', { 'payload' })
    local trash_path = vim.fs.joinpath(sb.root, 'trash', 'slot')
    local sidecar = metadata.path(trash_path)

    local cases = {
      { name = 'invalid JSON', bytes = 'not json\n' },
      { name = 'non-table JSON', value = 'just a string' },
      { name = 'foreign format', value = { format = 'other', version = 1, reserved = true, original = original } },
      {
        name = 'unsupported version',
        value = { format = 'direct-trash', version = 2, reserved = true, original = original },
      },
      {
        name = 'not a reservation',
        value = { format = 'direct-trash', version = 1, reserved = false, original = original },
      },
      {
        name = 'different original path',
        value = {
          format = 'direct-trash',
          version = 1,
          reserved = true,
          original = paths.canonical(vim.fs.joinpath(sb.root, 'other.txt')),
        },
      },
    }
    for _, case in ipairs(cases) do
      if case.bytes then
        ensure_parent(sidecar)
        H.assert_true(log.write_raw_atomic(sidecar, case.bytes), 'write invalid fixture')
      else
        write_json(sidecar, case.value)
      end
      local written, err = metadata.write(trash_path, original)
      H.assert_nil(written, case.name .. ' is refused')
      H.assert_eq(err, 'trash slot metadata already exists', case.name .. ' has a stable diagnostic')
    end
  end)

  H.it('updates an existing reservation for the same original path', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'original.txt', { 'payload' })
    local trash_path = vim.fs.joinpath(sb.root, 'trash', 'slot')
    write_json(metadata.path(trash_path), {
      format = 'direct-trash',
      version = 1,
      reserved = true,
      original = paths.canonical(original),
    })

    local written, err = metadata.write(trash_path, original)

    H.assert_true(written == true, 'a matching reservation is rewritten: ' .. tostring(err))
    local value = read_json(metadata.path(trash_path))
    H.assert_false(value.reserved, 'the slot becomes an active deletion record')
    H.assert_eq(value.original, paths.canonical(original), 'the original path is retained')
  end)

  H.it('writes a reservation for a fresh slot and updates a matching one', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'reserved.txt', { 'payload' })
    local trash_path = vim.fs.joinpath(sb.root, 'trash', 'slot')

    local written, err = metadata.write_reservation(trash_path, original)
    H.assert_true(written == true, 'a fresh reservation is written: ' .. tostring(err))
    local value = read_json(metadata.path(trash_path))
    H.assert_true(value.reserved, 'the sidecar marks the slot reserved')
    H.assert_true(metadata.reserved(trash_path), 'the reservation predicate agrees')

    local rewritten, rewrite_err = metadata.write_reservation(trash_path, original)
    H.assert_true(rewritten == true, 'a matching reservation is rewritten: ' .. tostring(rewrite_err))
  end)

  H.it('refuses a damaged reservation sidecar', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'damaged.txt', { 'payload' })
    local trash_path = vim.fs.joinpath(sb.root, 'trash', 'slot')
    ensure_parent(metadata.path(trash_path))
    H.assert_true(log.write_raw_atomic(metadata.path(trash_path), 'broken\n'), 'write a damaged reservation')

    local written, err = metadata.write_reservation(trash_path, original)

    H.assert_nil(written, 'a damaged sidecar is not overwritten')
    H.assert_eq(err, 'trash slot metadata is damaged', 'the damage is reported distinctly from an occupied slot')
  end)

  H.it('rejects a reservation sidecar whose original path differs', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'first.txt', { 'payload' })
    local other = H.mkfile(sb.root, 'second.txt', { 'payload' })
    local trash_path = vim.fs.joinpath(sb.root, 'trash', 'slot')
    write_json(metadata.path(trash_path), {
      format = 'direct-trash',
      version = 1,
      reserved = true,
      original = paths.canonical(other),
    })

    local written, err = metadata.write_reservation(trash_path, original)

    H.assert_nil(written, 'a reservation for another path is refused')
    H.assert_eq(err, 'trash slot metadata is damaged', 'the mismatch is reported')
  end)

  H.it('refuses to overwrite ordinary metadata but replaces a matching reservation', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'original.txt', { 'payload' })
    local occupied = vim.fs.joinpath(sb.root, 'trash', 'occupied')

    H.assert_true(metadata.write(occupied, original), 'ordinary metadata is written')
    local overwritten, overwrite_err = metadata.write(occupied, original)
    H.assert_nil(overwritten, 'ordinary metadata cannot be overwritten')
    H.assert_eq(overwrite_err, 'trash slot metadata already exists')

    local reserved = vim.fs.joinpath(sb.root, 'trash', 'reserved')
    H.assert_true(metadata.write_reservation(reserved, original), 'a reservation is written')
    H.assert_true(metadata.reserved(reserved), 'the reservation is recognized')
    H.assert_true(metadata.write(reserved, original), 'ordinary metadata replaces the reservation')
  end)

  H.it('does not refresh a malformed reservation sidecar', function()
    local sb = H.sandbox()
    local original = H.mkfile(sb.root, 'original.txt', { 'payload' })
    local slot = vim.fs.joinpath(sb.root, 'trash', 'damaged')
    ensure_parent(metadata.path(slot))
    H.assert_true(log.write_raw_atomic(metadata.path(slot), 'not json\n'), 'write damaged sidecar')

    local written, err = metadata.write_reservation(slot, original)
    H.assert_nil(written, 'damaged metadata is not overwritten')
    H.assert_eq(err, 'trash slot metadata is damaged')
  end)
end)
