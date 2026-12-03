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

    local collapse = require('direct.buffer.collapse')
    local listing = require('direct.buffer.listing')
    local probe_calls = 0
    local restore = H.stub(listing, 'single_visible_child_with_snapshot', function()
      probe_calls = probe_calls + 1
      return nil, nil, nil, 'cannot inspect directory'
    end)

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
    H.assert_eq(probe_calls, 2, 'capture and projection both reach the injected probe failure')
    H.assert_nil(projected, 'projection refuses to continue when fallback inspection fails')
  end)
end)
