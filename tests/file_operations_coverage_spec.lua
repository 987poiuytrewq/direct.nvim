-- tests/file_operations_coverage_spec.lua -- fallback roots and rename preflight.
--
-- The main spec covers protocol scoping and normal edits. These focused cases
-- pin the compatibility fallbacks and the preflight refusals that must happen
-- before Neovim applies a WorkspaceEdit: folders without usable URIs, a failed
-- client lookup, conflicting rename options, missing sources, stale documents,
-- and missing change annotations.

local H = require('tests.support.harness')
local operations = require('direct.file_operations')

local function client(id, capabilities, options)
  options = options or {}
  return {
    id = id,
    server_capabilities = { workspace = { fileOperations = capabilities } },
    workspace_folders = options.folders,
    root_dir = options.root_dir,
    request = options.request,
    notify = options.notify or function() end,
  }
end

local function with_clients(clients, fn)
  local restore = H.stub(vim.lsp, 'get_clients', function() return clients end)
  local ok, err = xpcall(fn, debug.traceback)
  restore()
  if not ok then error(err) end
end

local function rename_pair(root, old_name, new_name)
  return {
    oldUri = vim.uri_from_fname(root .. '/' .. old_name),
    newUri = vim.uri_from_fname(root .. '/' .. new_name),
  }
end

H.describe('LSP file operations coverage', function()
  H.it('uses root_dir when folders have no usable URI and classifies folder filters', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'workspace')
    local directory = H.mkdir(root, 'subdir')
    local file = H.mkfile(root, 'file.txt', { 'x' })
    local missing = root .. '/missing.txt'
    local got
    local opted = client(1, {
      didCreate = { filters = { { scheme = 'file', pattern = { matches = 'folder' } } } },
    }, {
      folders = { { uri = 42 } },
      root_dir = root,
      notify = function(_, method, params) got = { method, params } end,
    })

    with_clients({ opted }, function() operations.notify('didCreateFiles', { directory, file, missing }) end)

    H.assert_eq(got[1], 'workspace/didCreateFiles')
    H.assert_eq(got[2].files, { { uri = vim.uri_from_fname(directory) } })
  end)

  H.it('returns no clients when the LSP client list cannot be read', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'workspace')
    local restore_error = H.stub(vim.lsp, 'get_clients', function() error('LSP is unavailable') end)
    local failed = operations.clients('didCreateFiles', { root .. '/new.txt' })
    restore_error()
    H.assert_eq(failed, {}, 'a failing get_clients call yields no clients')

    local restore_missing = H.stub(vim.lsp, 'get_clients', nil)
    local absent = operations.clients('didCreateFiles', { root .. '/new.txt' })
    restore_missing()
    H.assert_eq(absent, {}, 'a missing get_clients function yields no clients')
  end)

  H.it('refuses conflicting or missing rename preconditions before applying edits', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'workspace')
    local source = H.mkfile(root, 'source.txt', { 'SOURCE' })
    local occupied = H.mkfile(root, 'occupied.txt', { 'OCCUPIED' })
    local free_source = H.mkfile(root, 'free-source.txt', { 'FREE' })
    local edits = {
      {
        documentChanges = {
          {
            kind = 'rename',
            oldUri = vim.uri_from_fname(source),
            newUri = vim.uri_from_fname(occupied),
            options = { overwrite = true, ignoreIfExists = true },
          },
        },
      },
      {
        documentChanges = {
          {
            kind = 'rename',
            oldUri = vim.uri_from_fname(root .. '/missing.txt'),
            newUri = vim.uri_from_fname(root .. '/target.txt'),
          },
        },
      },
      {
        documentChanges = {
          {
            kind = 'rename',
            oldUri = vim.uri_from_fname(free_source),
            newUri = vim.uri_from_fname(root .. '/free-target.txt'),
          },
        },
      },
    }
    local index = 0
    local warnings = {}
    local opted = client(1, { willRename = true }, {
      folders = { { name = root, uri = vim.uri_from_fname(root) } },
      request = function(_, _, _, callback)
        index = index + 1
        callback(nil, edits[index])
        return true, index
      end,
    })

    local function preview(old_name, new_name)
      local outcome
      with_clients({ opted }, function()
        operations.will_rename(
          { rename_pair(root, old_name, new_name) },
          function(ok, err) outcome = { ok = ok, err = err } end,
          function(message) warnings[#warnings + 1] = message end
        )
      end)
      return outcome
    end

    local conflicting = preview('source.txt', 'occupied.txt')
    H.assert_false(conflicting.ok, 'conflicting overwrite and ignoreIfExists is refused')
    H.assert_true(
      tostring(conflicting.err):find('conflicting overwrite and ignoreIfExists', 1, true) ~= nil,
      tostring(conflicting.err)
    )
    H.assert_eq(vim.fn.readfile(source), { 'SOURCE' }, 'the source is untouched')
    H.assert_eq(vim.fn.readfile(occupied), { 'OCCUPIED' }, 'the occupied destination is untouched')

    local missing = preview('missing.txt', 'target.txt')
    H.assert_false(missing.ok, 'a missing rename source is refused')
    H.assert_true(tostring(missing.err):find('rename source is missing', 1, true) ~= nil, tostring(missing.err))

    local accepted = preview('free-source.txt', 'free-target.txt')
    H.assert_true(accepted.ok, 'a free rename destination is applied: ' .. tostring(accepted.err))
    H.assert_nil(vim.uv.fs_lstat(free_source), 'the source is moved')
    H.assert_eq(vim.fn.readfile(root .. '/free-target.txt'), { 'FREE' }, 'the destination receives the contents')
    H.assert_eq(#warnings, 2, 'only the two refused preflights emit warnings')
  end)

  H.it('refuses a stale document edit and a missing change annotation', function()
    local sb = H.sandbox()
    local root = H.mkdir(sb.root, 'workspace')
    local note = H.mkfile(root, 'note.txt', { 'ORIGINAL' })
    local note_uri = vim.uri_from_fname(note)
    local bufnr = vim.uri_to_bufnr(note_uri)
    local versions = vim.lsp.util.buf_versions
    local previous = versions[bufnr]
    versions[bufnr] = 9
    local edits = {
      {
        documentChanges = {
          {
            textDocument = { uri = note_uri, version = 1 },
            edits = {},
          },
        },
      },
      {
        changes = {
          [note_uri] = {
            {
              range = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 8 } },
              newText = 'UPDATED',
              annotationId = 'missing',
            },
          },
        },
      },
    }
    local index = 0
    local opted = client(1, { willRename = true }, {
      folders = { { name = root, uri = vim.uri_from_fname(root) } },
      request = function(_, _, _, callback)
        index = index + 1
        callback(nil, edits[index])
        return true, index
      end,
    })

    local function preview()
      local outcome
      with_clients({ opted }, function()
        operations.will_rename(
          { rename_pair(root, 'note.txt', 'renamed.txt') },
          function(ok, err) outcome = { ok = ok, err = err } end,
          function() end
        )
      end)
      return outcome
    end

    local stale = preview()
    H.assert_false(stale.ok, 'a stale buffer version refuses the edit')
    H.assert_true(tostring(stale.err):find('stale', 1, true) ~= nil, tostring(stale.err))

    local annotation = preview()
    H.assert_false(annotation.ok, 'an unknown annotation id refuses the edit')
    H.assert_true(tostring(annotation.err):find('missing change annotation', 1, true) ~= nil, tostring(annotation.err))

    if previous == nil then
      versions[bufnr] = nil
    else
      versions[bufnr] = previous
    end
    H.assert_eq(vim.fn.readfile(note), { 'ORIGINAL' }, 'neither refused edit changes the file')
  end)
end)
