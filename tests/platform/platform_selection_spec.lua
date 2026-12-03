local H = require('tests.support.harness')

H.describe('platform adapter selection', function()
  H.it('routes Windows_NT to the Windows implementation', function()
    local saved_platform = package.loaded['direct.platform']
    local saved_windows = package.loaded['direct.platform.windows']
    local saved_posix = package.loaded['direct.platform.posix']
    local real_uname = vim.uv.os_uname
    local implementation = { marker = 'windows' }
    package.loaded['direct.platform'] = nil
    package.loaded['direct.platform.windows'] = implementation
    package.loaded['direct.platform.posix'] = nil
    vim.uv.os_uname = function() return { sysname = 'Windows_NT' } end

    local selected = require('direct.platform')

    vim.uv.os_uname = real_uname
    package.loaded['direct.platform'] = saved_platform
    package.loaded['direct.platform.windows'] = saved_windows
    package.loaded['direct.platform.posix'] = saved_posix
    H.assert_eq(selected.marker, 'windows')
    H.assert_true(selected.is_windows)
    H.assert_eq(selected.path_style, 'win32')
  end)

  H.it('routes Darwin to the POSIX implementation', function()
    local saved_platform = package.loaded['direct.platform']
    local saved_windows = package.loaded['direct.platform.windows']
    local saved_posix = package.loaded['direct.platform.posix']
    local real_uname = vim.uv.os_uname
    local implementation = { marker = 'posix' }
    package.loaded['direct.platform'] = nil
    package.loaded['direct.platform.windows'] = nil
    package.loaded['direct.platform.posix'] = implementation
    vim.uv.os_uname = function() return { sysname = 'Darwin' } end

    local selected = require('direct.platform')

    vim.uv.os_uname = real_uname
    package.loaded['direct.platform'] = saved_platform
    package.loaded['direct.platform.windows'] = saved_windows
    package.loaded['direct.platform.posix'] = saved_posix
    H.assert_eq(selected.marker, 'posix')
    H.assert_false(selected.is_windows)
    H.assert_eq(selected.path_style, 'posix')
  end)
end)
