-- Platform adapter selected once at startup. OS-specific behavior lives in
-- platform/windows.lua and platform/posix.lua; the latter delegates
-- OS-specific operations to platform/linux.lua or platform/darwin.lua.
-- Feature modules use this shared contract.
local sysname = vim.uv.os_uname().sysname
local windows = sysname == 'Windows_NT'
local implementation
if windows then
  implementation = require('direct.platform.windows')
else
  implementation = require('direct.platform.posix')
end

implementation.is_windows = windows
implementation.separator = package.config:sub(1, 1)
implementation.path_style = windows and 'win32' or 'posix'

return implementation
