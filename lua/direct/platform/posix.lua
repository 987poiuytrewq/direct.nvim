-- POSIX platform implementation for path and filesystem primitives.
local M = {}
local linux = require('direct.platform.linux')
local darwin = require('direct.platform.darwin')
local UNSUPPORTED_RENAME_ERRNOS = {
  FreeBSD = { [1] = true, [22] = true, [45] = true, [78] = true },
  OpenBSD = { [1] = true, [22] = true, [78] = true, [91] = true },
  NetBSD = { [1] = true, [22] = true, [78] = true, [86] = true },
  DragonFly = { [1] = true, [22] = true, [45] = true, [78] = true },
}

function M.is_unsupported_rename_errno(code, sysname)
  if sysname == 'Linux' then return linux.is_unsupported_rename_errno(code) end
  if sysname == 'Darwin' then return darwin.is_unsupported_rename_errno(code) end
  local errno_set = UNSUPPORTED_RENAME_ERRNOS[sysname]
  return errno_set ~= nil and errno_set[tonumber(code)] == true
end

function M.canonical_path(path) return vim.fs.normalize(tostring(path)) end

function M.identity_path(path) return M.canonical_path(path) end

function M.validation_path(path) return path end

function M.strip_trailing_separator(path)
  if type(path) ~= 'string' then return path end
  local trimmed = path:gsub('/+$', '')
  return trimmed == '' and '/' or trimmed
end

function M.path_component(component, display_separator)
  if display_separator == '\\' then return component:gsub('\\', '/') end
  return component
end

function M.home_directory(home) return home end

function M.component_path_reason(component, path_style)
  if path_style == 'win32' then return require('direct.platform.windows_path').component_reason(component) end
  return nil
end

function M.file_identity(_path, _nofollow) return nil end

function M.create_symlink(target, link, _source_link) return vim.uv.fs_symlink(target, link) end

function M.rename_noreplace(src, dst, sysname)
  sysname = sysname or vim.uv.os_uname().sysname
  if sysname == 'Linux' then return linux.rename_noreplace(src, dst) end
  if sysname == 'Darwin' then return darwin.rename_noreplace(src, dst) end
  return nil, 'atomic no-replace rename is unavailable on ' .. tostring(sysname), 'ENOREPLACE'
end

function M.shellescape_path(path, _shell) return vim.fn.shellescape(path) end

function M.command_argv(shell, shellcmdflag, command)
  local argv = { shell }
  for _, flag in ipairs(vim.split(shellcmdflag, '%s+', { trimempty = true })) do
    argv[#argv + 1] = flag
  end
  argv[#argv + 1] = command
  return argv
end

function M.cleanup_command(_path) end

function M.acquire_file_lock(path)
  local loaded, ffi = pcall(require, 'ffi')
  if not loaded then return nil, 'same-host history locking requires LuaJIT FFI' end
  local source = debug.getinfo(1, 'S').source
  local declarations = require('direct.platform.ffi_declarations')
  local declared, declaration_err = declarations.load(ffi, source, 'posix.h', 'direct_posix_ffi_declarations')
  if not declared then
    local message = 'same-host history locking requires POSIX FFI declarations: '
    return nil, message .. tostring(declaration_err)
  end
  local fd, open_err = vim.uv.fs_open(path, 'a', 384)
  if not fd then return nil, tostring(open_err or 'could not open history lock') end
  if ffi.C.flock(fd, 2 + 4) ~= 0 then
    local code = tonumber(ffi.errno())
    local err = 'flock failed (errno ' .. tostring(code) .. ')'
    vim.uv.fs_close(fd)
    if code == 11 or code == 35 then return nil, err, 'EWOULDBLOCK' end
    return nil, err, code
  end
  return { fd = fd }
end

function M.release_file_lock(token)
  local loaded, ffi = pcall(require, 'ffi')
  if not loaded then return nil, 'same-host history locking requires LuaJIT FFI' end
  local unlocked = ffi.C.flock(token.fd, 8) == 0
  local unlock_err = not unlocked and ('flock unlock failed (errno ' .. tostring(ffi.errno()) .. ')') or nil
  local closed, close_err = vim.uv.fs_close(token.fd)
  if not unlocked then return nil, unlock_err end
  if not closed then return nil, tostring(close_err or 'could not close history lock') end
  return true
end

return M
