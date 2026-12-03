-- tests/filesystem/fs_copy_rename_edge_spec.lua -- copy, move, rename, and probe edge behavior.
--
-- These tests exercise the remaining filesystem contracts that the main
-- fs_spec leaves to integration callers: the native no-replace probe, the
-- case-only rename repair loop, exclusive-tree verification, asynchronous
-- copies/renames, and the close/timeout error reporting seams. Every failure
-- is injected through a documented module-table seam so the assertions describe
-- a deterministic filesystem state rather than scheduler timing.

local H = require('tests.support.harness')
local fs = require('direct.fs')
local platform = require('direct.platform')

-- Full-suite runs execute with the LuaCov hook enabled and compete with other
-- tests for the event loop. Real filesystem callbacks then take far longer than
-- in a focused run, so wait on the callback's completion flag with a generous
-- budget rather than the five seconds that was enough in isolation.
local ASYNC_WAIT_MS = 60000

local function wait_until(condition)
  assert(type(condition) == 'function', 'wait_until requires a completion predicate, not a boolean flag')
  return vim.wait(ASYNC_WAIT_MS, condition, 5)
end

local function call_async(operation, ...)
  local count = select('#', ...)
  local args = {}
  for index = 1, count do
    args[index] = select(index, ...)
  end
  local finished, result, value, err = false, nil, nil, nil
  args[count + 1] = function(ok, callback_value, failure)
    finished = true
    result = ok
    value = callback_value
    err = failure
  end
  operation(unpack(args, 1, count + 1))
  return function() return finished end, function() return result, value, err end
end

-- Run one EXDEV file move with optional fault injection. `options.stubs` is a
-- factory receiving the source/destination paths; `options.rename` can claim a
-- rename call after the forced EXDEV report by returning true plus its results.
local function move_across_devices(sb, options)
  options = options or {}
  local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
  local destination = sb.root .. '/destination.txt'
  local real_rename = fs.rename_noreplace
  local stubs = {}
  for _, extra in ipairs(options.stubs and options.stubs(source, destination) or {}) do
    stubs[#stubs + 1] = H.stub(extra[1], extra[2], extra[3])
  end
  stubs[#stubs + 1] = H.stub(fs, 'rename_noreplace', function(from, to, identity)
    if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
    if options.rename then
      local claimed, ok, err, code = options.rename(from, to, identity, real_rename)
      if claimed then return ok, err, code end
    end
    return real_rename(from, to, identity)
  end)
  local finished, result, err = false, nil, nil
  fs.rename_async(source, destination, function(ok, _, failure)
    finished, result, err = true, ok, failure
  end)
  local completed = wait_until(function() return finished end)
  for index = #stubs, 1, -1 do
    stubs[index]()
  end
  return completed, result, err, source, destination
end

local function has_source_quarantine(root)
  for _, name in ipairs(vim.fn.readdir(root)) do
    if name:find('^%.direct%-exdev%-source%-') then return true end
  end
  return false
end

H.describe('filesystem copy, move, and rename edge behavior', function()
  H.it('unique_temp_path rejects an empty parent and names entries inside a valid one', function()
    local ok, err = fs.unique_temp_path(nil)
    H.assert_nil(ok, 'a missing parent is rejected')
    H.assert_eq(err, 'invalid parent path')

    local sb = H.sandbox()
    local path = fs.unique_temp_path(sb.root, 'spec')
    H.assert_true(type(path) == 'string', 'a valid parent produces a path')
    H.assert_eq(vim.fs.dirname(path), sb.root, 'the temp path stays under the requested parent')
    H.assert_true(vim.fs.basename(path):find('%.direct%-spec%-') ~= nil, 'the tag and pid prefix are present')
    H.assert_nil(vim.uv.fs_lstat(path), 'the helper does not create the path')
  end)

  H.it('probe_rename_noreplace proves no-replace support without leaving probe files', function()
    local sb = H.sandbox()
    local created = H.mkdir(sb.root, 'probe-root')
    local ok, err = fs.probe_rename_noreplace(created)
    H.assert_true(ok == true, 'a supported filesystem passes the occupancy probe: ' .. tostring(err))
    H.assert_eq(vim.fn.glob(created .. '/.direct-health-rename-*'), '', 'probe files are removed')
    H.assert_eq(H.ls(created), {}, 'the probe directory keeps no artifacts')

    local invalid, invalid_err = fs.probe_rename_noreplace(nil)
    H.assert_nil(invalid, 'a missing probe directory is rejected')
    H.assert_eq(invalid_err, 'invalid probe directory')
  end)

  H.it('probe_rename_noreplace reports creation and cleanup failures it cannot recover from', function()
    local sb = H.sandbox()
    local missing = sb.root .. '/missing-probe-dir/probe'
    local restore = H.stub(fs, 'unique_temp_path', function() return missing end)
    local ok, err = fs.probe_rename_noreplace(sb.root)
    restore()

    H.assert_nil(ok, 'a probe file that cannot be created fails the probe')
    H.assert_true(
      type(err) == 'string' and err:find('ENOENT', 1, true) ~= nil,
      'the creation error propagates: ' .. tostring(err)
    )
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-health-rename-*'), '', 'nothing is left behind')
  end)

  H.it('a case-only rename preserves the entry and its inode', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'CaseFile.txt', { 'CASE' })
    local destination = sb.root .. '/casefile.txt'
    if not fs.same_entry(source, destination) then H.skip('the host filesystem is case-sensitive') end
    local inode = H.inode_of(source)

    local ok, err = fs.rename(source, destination)
    H.assert_true(ok == true, 'the case-only rename succeeds: ' .. tostring(err))
    H.assert_false(vim.tbl_contains(H.ls(sb.root), 'CaseFile.txt'), 'the old spelling is gone')
    H.assert_true(vim.tbl_contains(H.ls(sb.root), 'casefile.txt'), 'the requested spelling remains')
    H.assert_eq(vim.fn.readfile(destination), { 'CASE' }, 'the contents are unchanged')
    H.assert_eq(H.inode_of(destination), inode, 'the entry is renamed, not copied')
  end)

  H.it('a failed case-only rename restores the original spelling', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'RestoreMe.txt', { 'KEEP' })
    local destination = sb.root .. '/restoreme.txt'
    if not fs.same_entry(source, destination) then H.skip('the host filesystem is case-sensitive') end
    local real = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if to == destination then return nil, 'EACCES: simulated placement failure', 'EACCES' end
      return real(from, to, identity)
    end)
    H.capture_messages()
    local ok, err = fs.rename(source, destination)
    restore()

    H.assert_nil(ok, 'the rename fails instead of losing the entry')
    H.assert_true(tostring(err):find('EACCES', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'KEEP' }, 'the original spelling and contents are restored')
    H.assert_true(vim.tbl_contains(H.ls(sb.root), 'RestoreMe.txt'), 'the original spelling is restored')
    H.assert_false(vim.tbl_contains(H.ls(sb.root), 'restoreme.txt'), 'the requested spelling was never committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-case-rename-*'), '', 'the case-rename temp is cleaned up')
  end)

  H.it('renaming a path onto itself reports existence instead of moving it', function()
    local sb = H.sandbox()
    local present = H.mkfile(sb.root, 'present.txt', { 'P' })
    H.assert_true(fs.rename(present, present) == true, 'an existing identity is a no-op success')

    local missing = sb.root .. '/missing.txt'
    local ok, err = fs.rename(missing, missing)
    H.assert_nil(ok, 'a missing identity does not report success')
    H.assert_true(tostring(err):find('source does not exist', 1, true) ~= nil, tostring(err))
  end)

  H.it('copy_file_exclusive rejects invalid input and reports copy failures with their code', function()
    local invalid, invalid_err = fs.copy_file_exclusive(1, 'destination')
    H.assert_nil(invalid, 'non-string sources are rejected')
    H.assert_eq(invalid_err, 'invalid path')

    local sb = H.sandbox()
    local ok, err, code = fs.copy_file_exclusive(sb.root .. '/missing.txt', sb.root .. '/copy.txt')
    H.assert_nil(ok, 'a missing source does not produce a destination')
    H.assert_true(type(err) == 'string' and #err > 0, 'the copy failure carries an error')
    H.assert_eq(code, 'ENOENT', 'the libuv error code is preserved')
    H.assert_nil(vim.uv.fs_lstat(sb.root .. '/copy.txt'), 'no destination is created')
  end)

  H.it('probe_rename_noreplace reports a target probe that cannot be created', function()
    local sb = H.sandbox()
    local calls = 0
    local restore = H.stub(fs, 'unique_temp_path', function(directory, tag)
      calls = calls + 1
      if tag == 'health-rename-src' then return directory .. '/probe-src' end
      return directory .. '/missing/probe-dst'
    end)
    local ok, err = fs.probe_rename_noreplace(sb.root)
    restore()

    H.assert_nil(ok, 'a target probe that cannot be created fails the probe')
    H.assert_true(tostring(err):find('ENOENT', 1, true) ~= nil, tostring(err))
    H.assert_eq(calls, 2, 'both probe paths are attempted')
    H.assert_nil(vim.uv.fs_lstat(sb.root .. '/probe-src'), 'the source probe is cleaned up')
  end)

  H.it('probe_rename_noreplace reports cleanup that cannot remove its own probe', function()
    local sb = H.sandbox()
    local blocker = H.mkdir(sb.root, 'blocker')
    local restore = H.stub(fs, 'unique_temp_path', function() return blocker end)
    local ok, err = fs.probe_rename_noreplace(sb.root)
    restore()

    H.assert_nil(ok, 'a probe file that cannot be cleaned up fails the probe')
    H.assert_true(tostring(err):find('could not remove no-replace probe file', 1, true) ~= nil, tostring(err))
    H.assert_true(fs.is_dir(blocker), 'the blocking directory is left for its owner')
  end)

  H.it('probe_rename_noreplace refuses a filesystem that replaces an occupied target', function()
    local sb = H.sandbox()
    fs._reset_rename_capability_cache()
    local restore = H.stub(fs, 'rename_noreplace', function() return true end)
    local ok, err = fs.probe_rename_noreplace(sb.root)
    restore()
    fs._reset_rename_capability_cache()

    H.assert_nil(ok, 'a primitive that replaces the occupied probe target is refused')
    H.assert_true(tostring(err):find('safe no-replace renames', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-health-rename-*'), '', 'both probe files are cleaned up')
  end)

  H.it('probe_rename_noreplace reports a probe write failure', function()
    local sb = H.sandbox()
    local restore = H.stub(vim.uv, 'fs_write', function() return nil, 'EIO: probe write failed' end)
    local ok, err = fs.probe_rename_noreplace(sb.root)
    restore()

    H.assert_nil(ok, 'a probe that cannot be written fails the probe')
    H.assert_true(tostring(err):find('EIO', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-health-rename-*'), '', 'the failed probe file is removed')
  end)

  H.it('copy_tree best-effort skips a top-level symlink instead of following it', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'target.txt', { 'TARGET' })
    local link = sb.root .. '/top-link'
    H.assert_true(H.symlink(target, link) == true, 'created a top-level symlink')
    local restore = H.stub(fs, 'is_dir', function() return true end)
    local ok, skipped = fs.copy_tree(link, sb.root .. '/copy')
    restore()

    H.assert_true(ok == true, 'a best-effort copy of an unreproducible entry succeeds')
    H.assert_eq(#skipped, 1, 'the skipped entry is reported')
    H.assert_eq(skipped[1].path, link)
    H.assert_eq(skipped[1].kind, 'symlink')
    H.assert_nil(vim.uv.fs_lstat(sb.root .. '/copy'), 'no stand-in destination is created')
  end)

  H.it('copy_tree_exclusive refuses a private copy whose identity cannot be verified', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'source')
    H.mkfile(source, 'a.txt', { 'a' })
    local destination = sb.root .. '/destination'
    local restore = H.stub(fs, 'copy_tree', function() return true, nil, {} end)

    local ok, err = fs.copy_tree_exclusive(source, destination, { require_complete = true })
    restore()

    H.assert_nil(ok, 'an unverifiable private tree is refused')
    H.assert_eq(err, 'could not verify private copy tree identity')
    H.assert_nil(vim.uv.fs_lstat(destination), 'the destination is never committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-copy-tree-*'), '', 'the private temp directory is removed')
  end)

  H.it('copy_tree_exclusive refuses a source changed after its private copy', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'source')
    H.mkfile(source, 'a.txt', { 'a' })
    local destination = sb.root .. '/destination'
    local real_copy_tree = fs.copy_tree
    local restore = H.stub(fs, 'copy_tree', function(from, to, opts)
      local ok, skipped, created = real_copy_tree(from, to, opts)
      if ok then H.mkfile(source, 'late.txt', { 'LATE' }) end
      return ok, skipped, created
    end)

    local ok, err = fs.copy_tree_exclusive(source, destination, {
      require_complete = true,
      verify_source = true,
    })
    restore()

    H.assert_nil(ok, 'a source that changed after copying is refused')
    H.assert_true(
      tostring(err):find('changed before placement', 1, true) ~= nil,
      'the reason names the verification failure: ' .. tostring(err)
    )
    H.assert_nil(vim.uv.fs_lstat(destination), 'the changed tree is not committed')
    H.assert_eq(vim.fn.readfile(source .. '/late.txt'), { 'LATE' }, 'the source change is preserved')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-copy-tree-*'), '', 'the private temp directory is removed')
  end)

  H.it('copy_tree_exclusive preserves the source when the final placement is occupied', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'source')
    H.mkfile(source, 'a.txt', { 'a' })
    local destination = sb.root .. '/destination'
    local restore = H.stub(
      fs,
      'rename_noreplace',
      function() return nil, 'destination exists: ' .. destination, 'EEXIST' end
    )

    local ok, err = fs.copy_tree_exclusive(source, destination, { require_complete = true })
    restore()

    H.assert_nil(ok, 'an occupied final destination refuses the commit')
    H.assert_true(tostring(err):find('destination exists', 1, true) ~= nil, tostring(err))
    H.assert_nil(vim.uv.fs_lstat(destination), 'the occupied path is untouched')
    H.assert_eq(vim.fn.readfile(source .. '/a.txt'), { 'a' }, 'the source remains intact')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-copy-tree-*'), '', 'the private temp directory is removed')
  end)

  H.it('copy_tree_async copies one file and reports copy failure through the callback', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'ASYNC' })
    local destination = sb.root .. '/destination.txt'
    local finished, ok = call_async(fs.copy_tree_async, source, destination)
    H.assert_true(wait_until(finished), 'the asynchronous file copy completes')
    local result, _, failure = ok()
    H.assert_true(result == true, 'the file copy succeeds: ' .. tostring(failure))
    H.assert_eq(vim.fn.readfile(destination), { 'ASYNC' }, 'the bytes are copied')

    local failed_finished, failed_ok, failed_err = call_async(fs.copy_tree_async, source, sb.root .. '/missing/dst')
    H.assert_true(wait_until(failed_finished), 'the failing copy completes')
    local failed, _, failed_failure = failed_ok()
    H.assert_false(failed, 'a copy into a missing directory fails')
    H.assert_true(
      type(failed_failure or failed_err) == 'string' and #tostring(failed_failure or failed_err) > 0,
      'the copy failure carries an error'
    )
  end)

  H.it('copy_tree_async reports missing, unsupported, and unlistable sources', function()
    local sb = H.sandbox()
    local missing_finished, missing_ok = call_async(fs.copy_tree_async, sb.root .. '/missing', sb.root .. '/dst')
    H.assert_true(wait_until(missing_finished), 'a missing source completes')
    local missing, _, missing_err = missing_ok()
    H.assert_false(missing, 'a missing source fails')
    H.assert_true(tostring(missing_err):find('cannot stat source', 1, true) ~= nil, tostring(missing_err))

    local fifo = sb.root .. '/pipe'
    local made, reason = H.mkfifo(fifo)
    if not made then H.skip(reason) end
    local fifo_finished, fifo_ok = call_async(fs.copy_tree_async, fifo, sb.root .. '/fifo-dst')
    H.assert_true(wait_until(fifo_finished), 'an unsupported source completes')
    local fifo_result, _, fifo_err = fifo_ok()
    H.assert_false(fifo_result, 'an unsupported source type fails')
    H.assert_true(tostring(fifo_err):find('unsupported source type', 1, true) ~= nil, tostring(fifo_err))

    local directory = H.mkdir(sb.root, 'directory')
    H.mkfile(directory, 'a.txt', { 'a' })
    local list_restore = H.stub(fs, 'list_dir', function() return nil, 'EACCES' end)
    local list_finished, list_ok = call_async(fs.copy_tree_async, directory, sb.root .. '/dir-dst')
    H.assert_true(wait_until(list_finished), 'a directory whose listing fails completes')
    list_restore()
    local list_result, _, list_err = list_ok()
    H.assert_false(list_result, 'an unlistable directory fails')
    H.assert_true(tostring(list_err):find('cannot list', 1, true) ~= nil, tostring(list_err))
  end)

  H.it('copy_tree_async copies a nested tree, reports skipped symlinks, and emits progress', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'tree')
    H.mkfile(source, 'top.txt', { 'top' })
    local nested = H.mkdir(source, 'nested')
    H.mkfile(nested, 'deep.txt', { 'deep' })
    H.assert_true(H.symlink(source .. '/top.txt', source .. '/link') == true, 'created a symlink')
    local destination = sb.root .. '/copy'
    local progress, finished, result, skipped = {}, false, nil, nil
    fs.copy_tree_async(
      source,
      destination,
      function(ok, value)
        finished, result, skipped = true, ok, value
      end,
      function(copied, total, from, to)
        progress[#progress + 1] = { copied = copied, total = total, from = from, to = to }
      end
    )
    H.assert_true(wait_until(function() return finished end), 'the asynchronous tree copy completes')
    H.assert_true(result == true, 'the best-effort tree copy succeeds: ' .. tostring(skipped))
    H.assert_eq(#skipped, 1, 'the symlink is reported as skipped')
    H.assert_eq(skipped[1].path, source .. '/link')
    H.assert_fs_eq(destination, { 'nested/', 'nested/deep.txt', 'top.txt' }, 'the copyable tree is copied')
    H.assert_true(#progress == 2, 'progress is reported for every copied file')
    H.assert_eq(progress[#progress].copied, progress[#progress].total, 'progress reaches the total')
  end)

  H.it('rename_async rejects invalid paths and reports same-path existence', function()
    local sb = H.sandbox()
    local present = H.mkfile(sb.root, 'present.txt', { 'P' })
    local finished, ok = call_async(fs.rename_async, nil, present)
    H.assert_true(wait_until(finished), 'an invalid path completes')
    local result, _, err = ok()
    H.assert_false(result, 'an invalid path fails')
    H.assert_eq(err, 'invalid path')

    local same_finished, same_ok = call_async(fs.rename_async, present, present)
    H.assert_true(wait_until(same_finished), 'a same-path rename completes')
    local same = same_ok()
    H.assert_true(same == true, 'an existing same path is a no-op success')

    local missing = sb.root .. '/missing.txt'
    local missing_finished, missing_ok = call_async(fs.rename_async, missing, missing)
    H.assert_true(wait_until(missing_finished), 'a missing same-path rename completes')
    local missing_result, _, missing_err = missing_ok()
    H.assert_false(missing_result, 'a missing same path does not succeed')
    H.assert_true(tostring(missing_err):find('source does not exist', 1, true) ~= nil, tostring(missing_err))
  end)

  H.it('rename_async propagates non-EXDEV errors and moves a file across devices', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_rename = fs.rename_noreplace
    local restore_error = H.stub(
      fs,
      'rename_noreplace',
      function() return nil, 'EACCES: permission denied', 'EACCES' end
    )
    local denied_finished, denied_ok = call_async(fs.rename_async, source, destination)
    H.assert_true(wait_until(denied_finished), 'the denied rename completes')
    restore_error()
    local denied, _, denied_err = denied_ok()
    H.assert_false(denied, 'the non-EXDEV failure is propagated')
    H.assert_eq(denied_err, 'EACCES: permission denied')
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains after the denial')

    local injected, progress = false, {}
    local restore_exdev = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination and not injected then
        injected = true
        return nil, 'EXDEV: cross-device link not permitted', 'EXDEV'
      end
      return real_rename(from, to, identity)
    end)
    local finished, result, move_err = false, nil, nil
    fs.rename_async(source, destination, function(ok, _, failure)
      finished, result, move_err = true, ok, failure
    end, function(stage, from, to) progress[#progress + 1] = { stage = stage, from = from, to = to } end)
    H.assert_true(wait_until(function() return finished end), 'the EXDEV file move completes')
    restore_exdev()
    H.assert_true(result == true, 'the file move succeeds: ' .. tostring(move_err))
    H.assert_true(injected, 'the cross-device branch was exercised')
    H.assert_false(fs.exists(source), 'the verified source is removed')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination receives the bytes')
    H.assert_true(#progress > 0, 'the move reports progress')
  end)

  H.it('rename_async removes its temp when the inter-device copy fails', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_rename = fs.rename_noreplace
    local restore_rename = H.stub(fs, 'rename_noreplace', function(from, to)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to)
    end)
    local restore_copy = H.stub(
      vim.uv,
      'fs_copyfile',
      function(_, _, _, callback) callback('EIO: simulated copy failure') end
    )
    local finished, ok = call_async(fs.rename_async, source, destination)
    H.assert_true(wait_until(finished), 'the failed copy completes')
    restore_copy()
    restore_rename()
    local result, _, err = ok()
    H.assert_false(result, 'the move fails when its temp copy fails')
    H.assert_true(tostring(err):find('EIO', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source is untouched')
    H.assert_nil(vim.uv.fs_lstat(destination), 'no destination is committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-move-file-*'), '', 'the private temp is removed')
  end)

  H.it('rename_async refuses a source changed while its temp copy is verified', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'ORIGINAL' })
    local destination = sb.root .. '/destination.txt'
    local real_rename, real_copy = fs.rename_noreplace, vim.uv.fs_copyfile
    local restore_rename = H.stub(fs, 'rename_noreplace', function(from, to)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to)
    end)
    local restore_copy = H.stub(vim.uv, 'fs_copyfile', function(from, to, opts, callback)
      return real_copy(from, to, opts, function(copy_err)
        vim.schedule(function()
          if not copy_err then vim.fn.writefile({ 'CHANGED' }, source) end
          callback(copy_err)
        end)
      end)
    end)
    local finished, ok = call_async(fs.rename_async, source, destination)
    H.assert_true(wait_until(finished), 'the changed-source move completes')
    restore_copy()
    restore_rename()
    local result, _, err = ok()
    H.assert_false(result, 'a source changed before placement is refused')
    H.assert_true(
      tostring(err):find('changed before placement', 1, true) ~= nil,
      'the reason names the verification failure: ' .. tostring(err)
    )
    H.assert_eq(vim.fn.readfile(source), { 'CHANGED' }, 'the changed source is preserved')
    H.assert_nil(vim.uv.fs_lstat(destination), 'the destination is not committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-move-file-*'), '', 'the private temp is removed')
  end)

  H.it('rename_async preserves a source that disappears after the EXDEV report', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local restore = H.stub(fs, 'rename_noreplace', function(from, to)
      if from == source and to == destination then
        vim.uv.fs_unlink(source)
        return nil, 'EXDEV: cross-device link', 'EXDEV'
      end
      return nil, 'unexpected call'
    end)
    local finished, ok = call_async(fs.rename_async, source, destination)
    H.assert_true(wait_until(finished), 'the vanished-source move completes')
    restore()
    local result, _, err = ok()
    H.assert_false(result, 'a source that vanished is not reported as moved')
    H.assert_true(tostring(err):find('cannot stat source', 1, true) ~= nil, tostring(err))
    H.assert_nil(vim.uv.fs_lstat(destination), 'the destination is not created')
  end)

  H.it('rename_async refuses a temp placement that loses its destination race', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_rename = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      if to == destination and from:find('/.direct-move-file-', 1, true) then
        return nil, 'destination exists: ' .. destination, 'EEXIST'
      end
      return real_rename(from, to, identity)
    end)
    local finished, ok = call_async(fs.rename_async, source, destination)
    H.assert_true(wait_until(finished), 'the placement race completes')
    restore()
    local result, _, err = ok()
    H.assert_false(result, 'a lost placement race refuses the move')
    H.assert_true(tostring(err):find('destination exists', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains available')
    H.assert_nil(vim.uv.fs_lstat(destination), 'no destination is committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-move-file-*'), '', 'the private temp is removed')
  end)

  H.it('rename_async recreates a symlink across devices and refuses unsupported types', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'target.txt', { 'TARGET' })
    local source = sb.root .. '/source-link'
    local destination = sb.root .. '/destination-link'
    H.assert_true(H.symlink(target, source) == true, 'created a source symlink')
    local real_rename = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to, identity)
    end)
    local finished, ok = call_async(fs.rename_async, source, destination)
    restore()

    H.assert_true(wait_until(finished), 'the symlink move completes')
    local result, _, move_err = ok()
    H.assert_true(result == true, 'the symlink move succeeds: ' .. tostring(move_err))
    H.assert_nil(vim.uv.fs_lstat(source), 'the source link is removed')
    H.assert_eq(vim.uv.fs_readlink(destination), target, 'the link target is recreated verbatim')
    H.assert_eq(vim.fn.readfile(destination), { 'TARGET' }, 'the recreated link resolves')

    local fifo = sb.root .. '/pipe'
    local made, reason = H.mkfifo(fifo)
    if not made then H.skip(reason) end
    local restore_fifo = H.stub(fs, 'rename_noreplace', function(from, to)
      if from == fifo and to == sb.root .. '/pipe-dst' then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return nil, 'unexpected call'
    end)
    local fifo_finished, fifo_ok = call_async(fs.rename_async, fifo, sb.root .. '/pipe-dst')
    restore_fifo()
    H.assert_true(wait_until(fifo_finished), 'the unsupported source completes')
    local fifo_result, _, fifo_err = fifo_ok()
    H.assert_false(fifo_result, 'an unsupported source type is refused')
    H.assert_true(tostring(fifo_err):find('unsupported source type', 1, true) ~= nil, tostring(fifo_err))
    H.assert_eq(vim.uv.fs_lstat(fifo).type, 'fifo', 'the FIFO is untouched')
  end)

  H.it('symlink moves retry a colliding temp and preserve a link changed before placement', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'target.txt', { 'TARGET' })
    local source = sb.root .. '/source-link'
    local destination = sb.root .. '/destination-link'
    H.assert_true(H.symlink(target, source) == true, 'created a source symlink')
    local real_create, real_rename = platform.create_symlink, fs.rename_noreplace
    local collisions = 0
    local restore_platform = H.stub(platform, 'create_symlink', function(link_target, link_path, link_source)
      if collisions == 0 then
        collisions = collisions + 1
        return nil, 'EEXIST: simulated temp collision', 'EEXIST'
      end
      return real_create(link_target, link_path, link_source)
    end)
    local restore_rename = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to, identity)
    end)
    local ok, err = fs.move_exdev(source, destination)
    restore_rename()
    restore_platform()

    H.assert_true(ok == true, 'the link move retries its private temp: ' .. tostring(err))
    H.assert_eq(collisions, 1, 'one colliding temp was reported')
    H.assert_eq(vim.uv.fs_readlink(destination), target, 'the link is committed after the retry')

    local changed_source = sb.root .. '/changed-link'
    H.assert_true(H.symlink(target, changed_source) == true, 'created a second source link')
    local changed_destination = sb.root .. '/changed-dst'
    local restore_rename_changed = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == changed_source and to == changed_destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to, identity)
    end)
    local restore_platform_changed = H.stub(platform, 'create_symlink', function(link_target, link_path, link_source)
      local created, create_err = real_create(link_target, link_path, link_source)
      if created then
        vim.uv.fs_unlink(changed_source)
        vim.uv.fs_symlink(sb.root .. '/other-target', changed_source)
      end
      return created, create_err
    end)
    local changed_ok, changed_err = fs.move_exdev(changed_source, changed_destination)
    restore_platform_changed()
    restore_rename_changed()

    H.assert_nil(changed_ok, 'a link changed by another writer is not moved')
    H.assert_true(tostring(changed_err):find('changed before placement', 1, true) ~= nil, tostring(changed_err))
    H.assert_eq(vim.uv.fs_readlink(changed_source), sb.root .. '/other-target', 'the changed source remains')
    H.assert_nil(vim.uv.fs_lstat(changed_destination), 'the destination is not committed')
  end)

  H.it('symlink moves reject a destination race and preserve the temp link', function()
    local sb = H.sandbox()
    local target = H.mkfile(sb.root, 'target.txt', { 'TARGET' })
    local source = sb.root .. '/source-link'
    local destination = sb.root .. '/destination-link'
    H.assert_true(H.symlink(target, source) == true, 'created a source symlink')
    local real_rename = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      if to == destination and from:find('/.direct-move-link-', 1, true) then
        return nil, 'destination exists: ' .. destination, 'EEXIST'
      end
      return real_rename(from, to, identity)
    end)
    local ok, err = fs.move_exdev(source, destination)
    restore()

    H.assert_nil(ok, 'the occupied destination refuses the link move')
    H.assert_true(tostring(err):find('destination exists', 1, true) ~= nil, tostring(err))
    H.assert_eq(vim.uv.fs_readlink(source), target, 'the source link remains')
    H.assert_nil(vim.uv.fs_lstat(destination), 'the destination is not committed')
    H.assert_eq(vim.fn.glob(sb.root .. '/.direct-move-link-*'), '', 'the private link temp is removed')
  end)

  H.it('touch reports fstat and close failures without truncating existing data', function()
    local sb = H.sandbox()
    local unverified = sb.root .. '/unverified.txt'
    local restore_fstat = H.stub(vim.uv, 'fs_fstat', function() return nil end)
    local ok, err = fs.touch(unverified)
    restore_fstat()
    H.assert_nil(ok, 'a newly created file that cannot be verified is reported')
    H.assert_true(tostring(err):find('could not verify', 1, true) ~= nil, tostring(err))
    H.assert_true(fs.exists(unverified), 'the created file is preserved')

    local unclosed = sb.root .. '/unclosed.txt'
    H.capture_messages()
    local restore_close = H.stub(vim.uv, 'fs_close', function() return nil, 'close failed' end)
    local closed_ok, closed_err = fs.touch(unclosed)
    restore_close()
    H.assert_nil(closed_ok, 'a close failure is reported')
    H.assert_true(tostring(closed_err):find('close failed', 1, true) ~= nil, tostring(closed_err))
    H.assert_true(fs.exists(unclosed), 'the created file is preserved')
    H.assert_notified('created file preserved', vim.log.levels.ERROR)
  end)

  H.it('mkdir_exclusive reports an ordinary filesystem error with its code', function()
    local sb = H.sandbox()
    local ok, err, code = fs.mkdir_exclusive(sb.root .. '/missing/child')
    H.assert_nil(ok, 'a directory under a missing parent is not created')
    H.assert_true(type(err) == 'string' and #err > 0, 'the failure carries an error')
    H.assert_eq(code, 'ENOENT', 'the libuv error code is preserved')
  end)

  H.it('a case-only rename reports when even restoring the original spelling fails', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'Broken.txt', { 'KEEP' })
    local destination = sb.root .. '/broken.txt'
    if not fs.same_entry(source, destination) then H.skip('the host filesystem is case-sensitive') end
    local real = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if to == destination then return nil, 'EACCES: placement refused', 'EACCES' end
      if to == source then return nil, 'EACCES: restore refused', 'EACCES' end
      return real(from, to, identity)
    end)
    H.capture_messages()
    local ok, err = fs.rename(source, destination)
    restore()

    H.assert_nil(ok, 'the rename fails')
    H.assert_true(
      tostring(err):find('case-only rename failed', 1, true) ~= nil and tostring(err):find('restore to', 1, true) ~= nil,
      'the error explains both failures: ' .. tostring(err)
    )
    local preserved = vim.fn.glob(sb.root .. '/.direct-case-rename-*')
    H.assert_true(preserved ~= '', 'the source is preserved at the reported temp path')
    H.assert_eq(vim.fn.readfile(preserved), { 'KEEP' }, 'the preserved copy keeps its contents')
    H.assert_notified('case-only rename failed', vim.log.levels.ERROR)
  end)

  H.it('same_contents detects different bytes and type mismatches', function()
    local sb = H.sandbox()
    local first = H.mkfile(sb.root, 'first.txt', { 'AAAA' })
    local second = H.mkfile(sb.root, 'second.txt', { 'BBBB' })
    H.assert_false(fs.same_contents(first, second), 'same-size different bytes are not equal')

    local directory = H.mkdir(sb.root, 'directory')
    H.assert_false(fs.same_contents(first, directory), 'different entry types are not equal')

    local missing, missing_err = fs.same_contents(first, sb.root .. '/missing.txt')
    H.assert_nil(missing, 'a missing side cannot be verified')
    H.assert_true(tostring(missing_err):find('disappeared', 1, true) ~= nil, tostring(missing_err))
  end)

  H.it('same_contents reports unreadable, unstable, and unclosable files', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'CONTENT' })
    local destination = H.mkfile(sb.root, 'destination.txt', { 'CONTENT' })
    H.assert_true(fs.same_contents(source, destination) == true, 'identical files match')

    if not H.is_windows() and not (vim.uv.getuid and vim.uv.getuid() == 0) then
      vim.uv.fs_chmod(destination, 0)
      local unreadable, unreadable_err = fs.same_contents(source, destination)
      vim.uv.fs_chmod(destination, 420)
      H.assert_nil(unreadable, 'an unreadable destination cannot be verified')
      H.assert_true(tostring(unreadable_err):find('cannot read destination', 1, true) ~= nil, tostring(unreadable_err))
    end

    local real_fstat = vim.uv.fs_fstat
    local restore_fstat = H.stub(vim.uv, 'fs_fstat', function() return nil end)
    local fstat_result, fstat_err = fs.same_contents(source, destination)
    restore_fstat()
    H.assert_nil(fstat_result, 'a failed fstat cannot verify the files')
    H.assert_true(tostring(fstat_err):find('fstat failed', 1, true) ~= nil, tostring(fstat_err))

    local calls = 0
    local restore_unstable = H.stub(vim.uv, 'fs_fstat', function(...)
      calls = calls + 1
      if calls > 2 then return nil end
      return real_fstat(...)
    end)
    local unstable, unstable_err = fs.same_contents(source, destination)
    restore_unstable()
    H.assert_false(unstable, 'a file that disappears during verification is not accepted')
    H.assert_true(
      tostring(unstable_err):find('fstat failed', 1, true) ~= nil
        or tostring(unstable_err):find('changed while being verified', 1, true) ~= nil,
      tostring(unstable_err)
    )

    local restore_read = H.stub(vim.uv, 'fs_read', function() return nil, 'EIO: read failed' end)
    local read_result, read_err = fs.same_contents(source, destination)
    restore_read()
    H.assert_nil(read_result, 'a read failure cannot verify the files')
    H.assert_true(tostring(read_err):find('read failed', 1, true) ~= nil, tostring(read_err))

    local restore_empty = H.stub(vim.uv, 'fs_read', function() return '' end)
    local empty_result, empty_err = fs.same_contents(source, destination)
    restore_empty()
    H.assert_nil(empty_result, 'a short read is treated as an unstable file')
    H.assert_true(tostring(empty_err):find('changed while being verified', 1, true) ~= nil, tostring(empty_err))

    local restore_close = H.stub(vim.uv, 'fs_close', function() return nil, 'EIO: close failed' end)
    local close_result, close_err = fs.same_contents(source, destination)
    restore_close()
    H.assert_nil(close_result, 'a close failure cannot verify the files')
    H.assert_true(tostring(close_err):find('close failed', 1, true) ~= nil, tostring(close_err))
  end)

  H.it('same_contents reports a directory that changes while it is verified', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'source')
    H.mkfile(source, 'one.txt', { 'ONE' })
    local destination = H.mkdir(sb.root, 'destination')
    H.mkfile(destination, 'one.txt', { 'ONE' })
    local real_list = fs.list_dir
    local injected = false
    local restore = H.stub(fs, 'list_dir', function(path)
      local names, err = real_list(path)
      if path == source and not injected then
        injected = true
        H.mkfile(source, 'late.txt', { 'LATE' })
      end
      return names, err
    end)
    local equal, reason = fs.same_contents(source, destination)
    restore()

    H.assert_true(injected, 'the source changed after its entries were listed')
    H.assert_false(equal, 'the changed directory is not equal')
    H.assert_true(tostring(reason):find('directory changed while being verified', 1, true) ~= nil, tostring(reason))
  end)

  H.it('copy_tree_exclusive reports an exhausted private temp directory', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'source')
    H.mkfile(source, 'a.txt', { 'a' })
    local restore = H.stub(fs, 'mkdir_exclusive', function() return nil, 'destination exists: collision', 'EEXIST' end)
    local ok, err = fs.copy_tree_exclusive(source, sb.root .. '/destination', { require_complete = true })
    restore()

    H.assert_nil(ok, 'no private directory means no copy')
    H.assert_eq(err, 'could not allocate a unique private temp directory')
    H.assert_nil(vim.uv.fs_lstat(sb.root .. '/destination'), 'the destination is not created')
  end)

  H.it('move_exdev refuses a temp whose identity cannot be verified', function()
    local sb = H.sandbox()
    local file = H.mkfile(sb.root, 'file.txt', { 'FILE' })
    local restore_identity = H.stub(fs, 'entry_identity', function() return nil end)
    local file_ok, file_err = fs.move_exdev(file, sb.root .. '/file-dst')
    restore_identity()
    H.assert_nil(file_ok, 'a file temp without identity is refused')
    H.assert_eq(file_err, 'could not verify private file temp identity')
    H.assert_eq(vim.fn.readfile(file), { 'FILE' }, 'the source batch file is untouched')

    local target = H.mkfile(sb.root, 'target.txt', { 'TARGET' })
    local link = sb.root .. '/link.txt'
    H.assert_true(H.symlink(target, link) == true, 'created a symlink')
    local restore_link_identity = H.stub(fs, 'entry_identity', function() return nil end)
    local link_ok, link_err = fs.move_exdev(link, sb.root .. '/link-dst')
    restore_link_identity()
    H.assert_nil(link_ok, 'a symlink temp without identity is refused')
    H.assert_eq(link_err, 'could not verify private symlink temp identity')
    H.assert_eq(vim.uv.fs_readlink(link), target, 'the source symlink is untouched')
  end)

  H.it('sync EXDEV moves report a source that cannot be restored after removal fails', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_rename, real_rm_file = fs.rename_noreplace, fs.rm_file
    local restore_rename = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if to == source and from:find('/.direct-exdev-source-', 1, true) then
        return nil, 'EEXIST: restore refused', 'EEXIST'
      end
      return real_rename(from, to, identity)
    end)
    local restore_rm = H.stub(fs, 'rm_file', function(path)
      if path:find('/.direct-exdev-source-', 1, true) then return nil, 'EACCES: removal refused' end
      return real_rm_file(path)
    end)
    H.capture_messages()
    local ok, err = fs.move_exdev(source, destination)
    restore_rm()
    restore_rename()

    H.assert_true(ok == true, 'the committed destination is still a completed move: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is intact')
    H.assert_nil(vim.uv.fs_lstat(source), 'the original source path is not recreated')
    H.assert_true(has_source_quarantine(sb.root), 'the source is preserved at the quarantine path')
    H.assert_notified('original source preserved at', vim.log.levels.ERROR)
  end)

  H.it('sync EXDEV moves report a quarantine directory that cannot be allocated', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_mkdir = fs.mkdir_exclusive
    local restore = H.stub(fs, 'mkdir_exclusive', function(path, mode)
      if path:find('/.direct-exdev-source-', 1, true) then return nil, 'EACCES: quarantine refused', 'EACCES' end
      return real_mkdir(path, mode)
    end)
    H.capture_messages()
    local ok, err = fs.move_exdev(source, destination)
    restore()

    H.assert_true(ok == true, 'the committed destination counts as success: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains when it cannot be quarantined')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is committed')
    H.assert_notified('could not allocate source quarantine', vim.log.levels.ERROR)
  end)

  H.it('sync EXDEV moves report a source that cannot be captured for removal', function()
    local sb = H.sandbox()
    local source = H.mkfile(sb.root, 'source.txt', { 'PAYLOAD' })
    local destination = sb.root .. '/destination.txt'
    local real_rename = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if to:find('/.direct-exdev-source-', 1, true) then return nil, 'EACCES: capture refused', 'EACCES' end
      return real_rename(from, to, identity)
    end)
    H.capture_messages()
    local ok, err = fs.move_exdev(source, destination)
    restore()

    H.assert_true(ok == true, 'the committed destination counts as success: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains when capture fails')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is committed')
    H.assert_notified('could not capture source for safe removal', vim.log.levels.ERROR)
  end)

  H.it('rename_async moves a directory tree containing a symlink across devices', function()
    local sb = H.sandbox()
    local source = H.mkdir(sb.root, 'tree')
    local target = H.mkfile(source, 'target.txt', { 'TARGET' })
    H.assert_true(H.symlink(target, source .. '/link.txt') == true, 'created a tree symlink')
    local destination = sb.root .. '/moved'
    local real_rename = fs.rename_noreplace
    local restore = H.stub(fs, 'rename_noreplace', function(from, to, identity)
      if from == source and to == destination then return nil, 'EXDEV: cross-device link', 'EXDEV' end
      return real_rename(from, to, identity)
    end)
    local completed, result, err = false, nil, nil
    fs.rename_async(source, destination, function(ok, _, failure)
      completed, result, err = true, ok, failure
    end)
    H.assert_true(wait_until(function() return completed end), 'the directory move completes')
    restore()

    H.assert_true(result == true, 'the directory move succeeds: ' .. tostring(err))
    H.assert_false(fs.exists(source), 'the verified source tree is removed')
    H.assert_eq(vim.fn.readfile(destination .. '/target.txt'), { 'TARGET' }, 'the tree contents are copied')
    H.assert_eq(vim.uv.fs_readlink(destination .. '/link.txt'), target, 'the symlink is recreated without following it')
  end)

  H.it('async EXDEV moves restore a source that could not be removed', function()
    local sb = H.sandbox()
    local completed, result, err, source, destination = move_across_devices(sb, {
      stubs = function()
        local real_unlink = vim.uv.fs_unlink
        return {
          {
            vim.uv,
            'fs_unlink',
            function(path, callback)
              if type(callback) == 'function' and path:find('/.direct-exdev-source-', 1, true) then
                return callback('EACCES: source removal refused')
              end
              return real_unlink(path, callback)
            end,
          },
        }
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination counts as success: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is committed')
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source is restored when removal fails')
    H.assert_notified('source could not be removed', vim.log.levels.ERROR)
    H.assert_false(has_source_quarantine(sb.root), 'the quarantine directory is cleaned')
  end)

  H.it('async EXDEV moves report an unrestorable source without losing the destination', function()
    local sb = H.sandbox()
    local source, destination
    local completed, result, err
    completed, result, err, source, destination = move_across_devices(sb, {
      stubs = function()
        local real_unlink = vim.uv.fs_unlink
        return {
          {
            vim.uv,
            'fs_unlink',
            function(path, callback)
              if type(callback) == 'function' and path:find('/.direct-exdev-source-', 1, true) then
                return callback('EACCES: source removal refused')
              end
              return real_unlink(path, callback)
            end,
          },
        }
      end,
      rename = function(from, to)
        if vim.fs.basename(to) == 'source.txt' and from:find('/.direct-exdev-source-', 1, true) then
          return true, nil, 'EEXIST: restore refused', 'EEXIST'
        end
        return false
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination is still a completed move')
    H.assert_nil(err, 'an unrestorable source is reported through a notification, not the callback error')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination remains intact')
    H.assert_nil(vim.uv.fs_lstat(source), 'the original source path is not silently recreated')
    H.assert_true(has_source_quarantine(sb.root), 'the original source is preserved at the quarantine path')
    H.assert_notified('original source preserved at', vim.log.levels.ERROR)
  end)

  H.it('async EXDEV moves restore a source whose identity changed before removal', function()
    local sb = H.sandbox()
    local replaced = false
    local completed, result, _, source, destination = move_across_devices(sb, {
      rename = function(old_path, new_path, identity, real_rename)
        local ok, err, code = real_rename(old_path, new_path, identity)
        if ok and new_path:find('/.direct-exdev-source-', 1, true) and not replaced then
          replaced = true
          vim.uv.fs_unlink(new_path)
          vim.fn.writefile({ 'REPLACED' }, new_path)
        end
        return true, ok, err, code
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination is still a completed move')
    H.assert_true(replaced, 'the quarantined source was replaced before removal')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is intact')
    H.assert_eq(vim.fn.readfile(source), { 'REPLACED' }, 'the changed source is restored, not deleted')
    local messages = H.messages()
    H.assert_true(
      messages:find('source identity changed before removal', 1, true) ~= nil
        or messages:find('source changed or could not be verified after copy: content mismatch', 1, true) ~= nil,
      'the source is preserved when its identity or contents change'
    )
  end)

  H.it('async EXDEV moves restore a source changed after its destination was verified', function()
    local sb = H.sandbox()
    local changed = false
    local completed, result, _, source, destination = move_across_devices(sb, {
      rename = function(old_path, new_path, identity, real_rename)
        local ok, err, code = real_rename(old_path, new_path, identity)
        if ok and new_path:find('/.direct-exdev-source-', 1, true) and not changed then
          changed = true
          vim.fn.writefile({ 'CHANGED' }, new_path)
        end
        return true, ok, err, code
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination is still a completed move')
    H.assert_true(changed, 'the quarantined source changed before comparison')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is intact')
    H.assert_eq(vim.fn.readfile(source), { 'CHANGED' }, 'the changed source is restored, not deleted')
    H.assert_notified('source changed or could not be verified', vim.log.levels.ERROR)
  end)

  H.it('async EXDEV moves keep both copies when the source quarantine cannot start', function()
    local sb = H.sandbox()
    local real_mkdir = vim.uv.fs_mkdir
    local completed, result, err, source, destination = move_across_devices(sb, {
      stubs = function()
        return {
          {
            fs,
            'mkdir_exclusive',
            function(path, mode)
              if path:find('/.direct-exdev-source-', 1, true) then
                return nil, 'EACCES: quarantine refused', 'EACCES'
              end
              return real_mkdir(path, mode or 493)
            end,
          },
        }
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination counts as success: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains when it cannot be quarantined')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is committed')
    H.assert_notified('could not allocate source quarantine', vim.log.levels.ERROR)
  end)

  H.it('async EXDEV moves keep both copies when the source cannot be captured', function()
    local sb = H.sandbox()
    local completed, result, err, source, destination = move_across_devices(sb, {
      rename = function(_, to)
        if to:find('/.direct-exdev-source-', 1, true) then return true, nil, 'EACCES: capture refused', 'EACCES' end
        return false
      end,
    })

    H.assert_true(completed, 'the move completes')
    H.assert_true(result == true, 'the committed destination counts as success: ' .. tostring(err))
    H.assert_eq(vim.fn.readfile(source), { 'PAYLOAD' }, 'the source remains when capture fails')
    H.assert_eq(vim.fn.readfile(destination), { 'PAYLOAD' }, 'the destination is committed')
    H.assert_notified('could not capture source for safe removal', vim.log.levels.ERROR)
  end)
end)
