-- Darwin-specific atomic no-replace rename support.
local M = {}
local ffi

local unsupported_rename_errnos = {
  [1] = true, -- EPERM
  [22] = true, -- EINVAL
  [45] = true, -- ENOTSUP
  [78] = true, -- ENOTSUP on some filesystems
}

function M.is_unsupported_rename_errno(code) return unsupported_rename_errnos[tonumber(code)] == true end

local function get_ffi()
  if ffi then return ffi end
  local loaded, module = pcall(require, 'ffi')
  if not loaded then return nil end
  ffi = module
  local source = debug.getinfo(1, 'S').source
  local declarations = require('direct.platform.ffi_declarations')
  local declared, declaration_err = declarations.load(ffi, source, 'darwin.h', 'direct_darwin_ffi_declarations')
  if not declared then
    ffi = nil
    return nil, tostring(declaration_err)
  end
  return ffi
end

function M.rename_noreplace(src, dst)
  local ffi_lib = get_ffi()
  if not ffi_lib then return nil, 'atomic no-replace rename is unavailable (LuaJIT FFI unavailable)' end

  local ok, result = pcall(ffi_lib.C.renamex_np, src, dst, 0x00000004) -- RENAME_EXCL
  if not ok then return nil, tostring(result) end
  if result == 0 then return true end

  local code = tonumber(ffi_lib.errno())
  local err_ok, err = pcall(function() return ffi_lib.string(ffi_lib.C.strerror(code)) end)
  local message = err_ok and err or ('errno ' .. tostring(code))
  if code == 17 then return nil, 'destination exists: ' .. dst, 'EEXIST' end
  if code == 18 then return nil, 'EXDEV: ' .. tostring(message), 'EXDEV' end
  local unsupported = M.is_unsupported_rename_errno(code)
  local unsupported_message = 'safe no-replace renames are not supported on this filesystem'
  if unsupported then return nil, unsupported_message, 'ENOREPLACE' end
  return nil, tostring(message), code
end

return M
