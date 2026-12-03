-- tests/buffer/collapse_fallback_spec.lua -- collapse fallback and diff filtering.
local H = require('tests.support.harness')

H.describe('single-entry collapse fallbacks', function()
  H.it('filters collapsed children with the Git-diff snapshot', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'root')
    local only = H.mkdir(root, 'only')
    H.mkfile(only, 'visible.txt', { 'content' })

    local git = require('direct.git')
    local collapse = require('direct.buffer.collapse')
    local restore = H.stub(git, 'status_for', function() return 'M' end)
    local lines = collapse.collapse_single_entry_paths(root, { 'only/' }, {
      capture = true,
      show_hidden = true,
      git_diff_only = true,
      git_diff = {},
      sort_options = {},
    })
    restore()

    H.assert_eq(lines, { 'only/' }, 'the single-entry directory remains one collapsed row')
  end)

  H.it('consults the live listing when no saved directory snapshot exists', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'root')
    local only = H.mkdir(root, 'only')
    H.mkfile(only, 'visible.txt', { 'content' })

    local collapse = require('direct.buffer.collapse')
    local lines = collapse.collapse_single_entry_paths(root, { 'only/' }, {
      state = {},
      sort_options = {},
    })

    H.assert_eq(lines, { 'only/' }, 'the fallback listing still collapses the chain')
  end)

  H.it('reports a listing failure and keeps the collapsed row in capture mode', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'root')
    local only = H.mkdir(root, 'only')
    H.mkfile(only, 'visible.txt', { 'content' })

    require('direct.buffer.buffer') -- attaches itself as the listing parent
    local collapse = require('direct.buffer.collapse')
    -- collapse resolves the listing reader through the attached parent at call
    -- time, so stub that table rather than a separately required one: a stale
    -- module table would let the real read succeed and the refusal never run.
    local listing_parent = require('direct.buffer.state').list_parent
    H.assert_true(type(listing_parent) == 'table', 'the listing parent is attached before stubbing its reader')
    local restore = H.stub(listing_parent, 'read', function() return nil, 'cannot read directory' end)

    local captured = collapse.collapse_single_entry_paths(root, { 'only/' }, {
      capture = true,
      sort_options = {},
    })
    local projected = collapse.collapse_single_entry_paths(root, { 'only/' }, {
      state = {},
      sort_options = {},
    })
    restore()

    H.assert_eq(captured, { 'only/' }, 'capture mode keeps the row it cannot expand')
    H.assert_nil(projected, 'projection refuses to continue when fallback inspection fails')
  end)
end)
