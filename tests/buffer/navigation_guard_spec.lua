-- Standalone buffer navigation attachment and pending-operation behavior.
--
-- navigation_module_spec only asserts the exported surface. These tests drive
-- the pending-operation refusals and the parent-module adapter so a refused
-- folding command never reaches the buffer facade.

local H = require('tests.support.harness')
local buffer_state = require('direct.buffer.state')
local folding = require('direct.folding')
local navigation = require('direct.buffer.navigation')
local pending = require('direct.pending')

H.describe('buffer navigation guards', function()
  H.it('passes the attached buffer module to each folding operation', function()
    local parent = { marker = 'parent' }
    local seen = {}
    local previous = buffer_state.list_parent
    buffer_state.list_parent = parent
    local restores = {
      H.stub(folding, 'expand_recursive', function(module)
        seen[#seen + 1] = { 'expand_recursive', module }
        return true
      end),
      H.stub(folding, 'toggle_recursive', function(module)
        seen[#seen + 1] = { 'toggle_recursive', module }
        return true
      end),
      H.stub(folding, 'expand_all', function(module)
        seen[#seen + 1] = { 'expand_all', module }
        return true
      end),
      H.stub(folding, 'collapse_all', function(module)
        seen[#seen + 1] = { 'collapse_all', module }
        return true
      end),
    }

    H.assert_true(navigation.expand_recursive(), 'recursive expand runs')
    H.assert_true(navigation.toggle_recursive(), 'recursive toggle runs')
    H.assert_true(navigation.expand_all(), 'expand all runs')
    H.assert_true(navigation.collapse_all(), 'collapse all runs')

    for index = #restores, 1, -1 do
      restores[index]()
    end
    buffer_state.list_parent = previous
    H.assert_eq(#seen, 4, 'every folding operation is reached')
    for _, call in ipairs(seen) do
      H.assert_eq(call[2], parent, call[1] .. ' receives the attached buffer module')
    end
  end)

  H.it('fails loudly when the parent module is not attached', function()
    local previous = buffer_state.list_parent
    buffer_state.list_parent = nil

    local ok, err = pcall(navigation.expand_recursive)

    buffer_state.list_parent = previous
    H.assert_false(ok, 'a detached parent is an internal error')
    H.assert_true(tostring(err):find('buffer.navigation parent is not attached', 1, true) ~= nil, tostring(err))
  end)

  H.it('refuses folding commands while another operation is pending', function()
    local previous = buffer_state.list_parent
    buffer_state.list_parent = {}
    local called = 0
    local restores = {
      H.stub(folding, 'expand_recursive', function() called = called + 1 end),
      H.stub(folding, 'toggle_recursive', function() called = called + 1 end),
      H.stub(folding, 'expand_all', function() called = called + 1 end),
      H.stub(folding, 'collapse_all', function() called = called + 1 end),
    }
    H.assert_true(pending.begin('sync'), 'claim the pending slot')

    H.assert_nil(navigation.expand_recursive())
    H.assert_nil(navigation.toggle_recursive())
    H.assert_nil(navigation.expand_all())
    H.assert_nil(navigation.collapse_all())

    pending.finish()
    for index = #restores, 1, -1 do
      restores[index]()
    end
    buffer_state.list_parent = previous
    H.assert_eq(called, 0, 'no folding operation runs while pending')
  end)
end)
