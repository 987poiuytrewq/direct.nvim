-- tests/plugin/coverage_pending_plan_spec.lua -- pending-save and plan-view edge paths.
local H = require('tests.support.harness')

H.describe('pending operation bookkeeping', function()
  H.it('completes a queued save whose start function returns an error', function()
    local pending = require('direct.pending')
    local outcome
    pending.enqueue_save(
      nil,
      function() return nil, 'cannot start save' end,
      function(ok, err) outcome = { ok = ok, err = err } end
    )
    H.assert_true(vim.wait(1000, function() return outcome ~= nil end), 'the queued save settles')
    H.assert_nil(outcome.ok, 'the save did not start')
    H.assert_eq(outcome.err, 'cannot start save', 'the start error reaches the callback')
  end)

  H.it('defers and runs cleanup only for the active buffer', function()
    local pending = require('direct.pending')
    local began, token = pending.begin('save', 42)
    H.assert_true(began, 'the operation begins')
    local cleaned = 0
    H.assert_false(pending.defer_cleanup(7, function() cleaned = cleaned + 1 end), 'another buffer is ignored')
    H.assert_true(pending.defer_cleanup(42, function() cleaned = cleaned + 1 end), 'the active buffer is accepted')
    pending.finish(token)
    H.assert_eq(cleaned, 1, 'the deferred cleanup runs at finish')
  end)

  H.it('keeps the listing state alive for a queued save whose buffer is wiped', function()
    local pending = require('direct.pending')
    local done, cleaned = false, false
    local request = pending.enqueue_save(77, function(complete)
      complete(true)
      return true
    end, function() done = true end)
    H.assert_not_nil(request, 'the save is queued')
    H.assert_true(pending.save_wiped(77, function() cleaned = true end), 'the queued buffer is matched')
    H.assert_false(pending.save_wiped(78, function() end), 'a different buffer is ignored')
    H.assert_true(vim.wait(1000, function() return done end), 'the queued save completes')
    H.assert_true(cleaned, 'the wipe cleanup runs with the save')
  end)

  H.it('reports a failing finish callback and refuses a busy operation', function()
    local pending = require('direct.pending')
    H.capture_messages()
    local began, token = pending.begin('sync', 1)
    H.assert_true(began, 'the operation begins')
    pending.defer_cleanup(1, function() error('cleanup exploded', 0) end)
    pending.finish(token)
    H.assert_notified('release a completed operation', vim.log.levels.ERROR)

    local began_again = pending.begin('sync', 1)
    H.assert_true(began_again, 'a new operation begins')
    H.assert_true(pending.refuse('delete'), 'a different operation is refused')
    H.assert_notified('cannot delete while sync is pending', vim.log.levels.WARN)
    pending.finish()
  end)
end)

H.describe('plan view empty state and close mapping', function()
  H.it('shows the empty plan and closes its floating window', function()
    local view = require('direct.plan_view')
    local bufnr, winid = view.show({ actions = {} }, nil, '/tmp/root')
    H.assert_true(vim.api.nvim_win_is_valid(winid), 'the floating window opens')
    local text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
    H.assert_true(text:find('No filesystem actions are planned.', 1, true) ~= nil, 'the empty plan is explained')

    local close
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, 'n')) do
      if map.lhs == 'q' and type(map.callback) == 'function' then
        close = map.callback
        break
      end
    end
    if close then
      vim.bo[bufnr].bufhidden = 'hide'
      close()
      H.assert_false(vim.api.nvim_win_is_valid(winid), 'q closes the floating window')
      if vim.api.nvim_buf_is_valid(bufnr) then close() end
    else
      vim.api.nvim_win_call(winid, function() vim.cmd('normal q') end)
      H.assert_false(vim.api.nvim_win_is_valid(winid), 'q closes the floating window')
    end
  end)
end)
