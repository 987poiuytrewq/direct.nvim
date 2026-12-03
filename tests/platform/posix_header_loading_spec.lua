local H = require('tests.support.harness')

local function load_posix_header()
  local ffi = require('ffi')
  local root = vim.fn.getcwd()
  local source = '@' .. vim.fs.joinpath(root, 'lua/direct/platform/posix.lua')
  return require('direct.platform.ffi_declarations').load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')
end

H.describe('POSIX FFI header loading', function()
  H.it('loads declarations repeatedly in the parent and fresh Neovim process', function()
    if H.is_windows() then H.skip('POSIX FFI headers are unavailable on Windows') end
    local loaded, err = load_posix_header()
    H.assert_true(loaded == true, tostring(err))
    local reloaded, reload_err = load_posix_header()
    H.assert_true(reloaded == true, tostring(reload_err))

    local sb = H.sandbox()
    local marker = vim.fs.joinpath(sb.root, 'child-loaded')
    local script = H.mkfile(sb.root, 'check_posix_header.lua', {
      'local root = assert(vim.env.DIRECT_FRESH_ROOT)',
      "package.path = root .. '/lua/?.lua;' .. package.path",
      "local source = root .. '/lua/direct/platform/posix.lua'",
      "local ffi = require('ffi')",
      "local declarations = require('direct.platform.ffi_declarations')",
      "local loaded, err = declarations.load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')",
      'assert(loaded == true, tostring(err))',
      "local reloaded, reload_err = declarations.load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')",
      'assert(reloaded == true, tostring(reload_err))',
      "local platform = require('direct.platform.posix')",
      "local token, lock_err = platform.acquire_file_lock(vim.fs.joinpath(vim.env.XDG_DATA_HOME, 'child-lock'))",
      'assert(token, tostring(lock_err))',
      'assert(platform.release_file_lock(token))',
      'vim.fn.writefile({"loaded"}, ' .. string.format('%q', marker) .. ')',
    })
    local process = vim.system({ vim.v.progpath, '--headless', '-l', script }, {
      env = {
        XDG_DATA_HOME = sb.data_home,
        DIRECT_FRESH_ROOT = vim.fn.getcwd(),
      },
      text = true,
    })
    local result = process:wait(10000)
    H.assert_not_nil(result)
    H.assert_eq(result.code, 0, tostring(result.stderr))
    H.assert_eq(vim.fn.readfile(marker), { 'loaded' })
  end)

  H.it('loads and uses the POSIX lock from a fresh platform module', function()
    if H.is_windows() then H.skip('POSIX file locks are unavailable on Windows') end
    local sb = H.sandbox()
    local path = vim.fs.joinpath(sb.root, 'fresh-lock')
    local platform = require('direct.platform.posix')
    local token, err = platform.acquire_file_lock(path)
    H.assert_not_nil(token, tostring(err))
    H.assert_true(platform.release_file_lock(token))
  end)

  H.it('accepts a previously loaded marker before attempting to reread the header', function()
    if H.is_windows() then H.skip('POSIX FFI headers are unavailable on Windows') end
    local ffi = require('ffi')
    local source = '@' .. vim.fs.joinpath(vim.fn.getcwd(), 'lua/direct/platform/posix.lua')
    local declarations = require('direct.platform.ffi_declarations')
    local loaded, err = declarations.load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')
    H.assert_true(loaded == true, tostring(err))

    local real_readfile = vim.fn.readfile
    local restore = H.stub(vim.fn, 'readfile', function(path, ...)
      if path:match('[/\\]posix%.h$') then error('header should not be reread') end
      return real_readfile(path, ...)
    end)
    local reloaded, reload_err = declarations.load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')
    restore()

    H.assert_true(reloaded == true, tostring(reload_err))
  end)
end)
