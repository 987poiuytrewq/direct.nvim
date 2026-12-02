-- tests/trash/coverage_metadata_paths_spec.lua -- trash sidecar collision guards.
local H = require('tests.support.harness')

H.describe('trash metadata collision guards', function()
  H.it('refuses to overwrite foreign slot metadata but refreshes a reservation', function()
    local sb = H.sandbox()
    local metadata = require('direct.trash.metadata')
    local source = H.mkfile(sb.root, 'source.txt', { 'content' })

    local trash = vim.fs.joinpath(sb.data_home, 'direct/trash/occupied')
    vim.fn.mkdir(vim.fs.dirname(trash), 'p')
    H.assert_true(metadata.write(trash, source), 'the first write records ordinary metadata')
    local written, err = metadata.write(trash, source)
    H.assert_nil(written, 'a second ordinary write is refused')
    H.assert_eq(err, 'trash slot metadata already exists', 'the collision is named')

    local reserved = vim.fs.joinpath(sb.data_home, 'direct/trash/reserved')
    H.assert_true(metadata.write_reservation(reserved, source), 'a slot can be reserved')
    H.assert_true(metadata.reserved(reserved), 'the reservation is visible')
    H.assert_true(metadata.write(reserved, source), 'ordinary metadata replaces the reservation atomically')
  end)

  H.it('refuses to refresh damaged reservation metadata', function()
    local sb = H.sandbox()
    local metadata = require('direct.trash.metadata')
    local log = require('direct.log')
    local source = H.mkfile(sb.root, 'source.txt', { 'content' })

    local trash = vim.fs.joinpath(sb.data_home, 'direct/trash/damaged')
    vim.fn.mkdir(vim.fs.dirname(trash), 'p')
    H.assert_true(log.write_raw_atomic(metadata.path(trash), 'not json\n'), 'write a damaged sidecar')

    local written, err = metadata.write_reservation(trash, source)
    H.assert_nil(written, 'the damaged sidecar is not replaced')
    H.assert_eq(err, 'trash slot metadata is damaged', 'the damage is named')
  end)
end)
