-- Win32 adapter behavior that needs no Win32 API calls.
--
-- The filesystem specs drive the native identity/rename primitives on a real
-- Windows host. These cases pin the pure path, quoting, and command-assembly
-- rules, which are plain Lua and therefore assert the same contract on every
-- platform.

local H = require('tests.support.harness')
local windows = require('direct.platform.windows')

H.describe('Windows adapter path and command rules', function()
  H.it('normalizes, compares, and strips Windows paths', function()
    H.assert_eq(windows.canonical_path('C:\\Users\\Dev'), 'C:/Users/Dev', 'separators normalize to forward slashes')
    H.assert_eq(windows.identity_path('C:\\Users\\DEV'), 'c:/users/dev', 'identity comparison is case-insensitive')
    H.assert_eq(windows.validation_path('C:\\a\\b'), 'C:/a/b', 'validation sees forward slashes')
    H.assert_eq(windows.path_component('a/b'), 'a\\b', 'display components use backslashes')

    H.assert_eq(windows.strip_trailing_separator(42), 42, 'a non-string is returned unchanged')
    H.assert_eq(windows.strip_trailing_separator('C:\\a\\\\'), 'C:\\a', 'trailing separators are removed')
    H.assert_eq(windows.strip_trailing_separator('C:\\'), 'C:\\', 'a drive root keeps its separator')
    H.assert_eq(windows.strip_trailing_separator('\\\\'), '\\', 'a bare separator collapses to one')
  end)

  H.it('reports the home directory only when it differs from the Windows profile', function()
    H.with_env({ USERPROFILE = 'C:\\Users\\Dev' }, function()
      H.assert_nil(windows.home_directory('C:\\Users\\Dev'), 'the profile itself is not a separate home')
      H.assert_eq(windows.home_directory('D:\\elsewhere'), 'D:\\elsewhere', 'a different home is reported')
      H.assert_nil(windows.home_directory(nil), 'an absent home stays absent')
    end)

    H.with_env(
      { USERPROFILE = '', HOMEDRIVE = 'C:', HOMEPATH = '\\Users\\Dev' },
      function()
        H.assert_nil(windows.home_directory('C:\\Users\\Dev'), 'HOMEDRIVE and HOMEPATH reconstruct the profile')
      end
    )
  end)

  H.it('applies Windows component rules only to Windows-style paths', function()
    H.assert_nil(windows.component_path_reason('con', 'posix'), 'POSIX listings keep Windows device names')
    H.assert_eq(
      windows.component_path_reason('con', 'win32'),
      'reserved Windows device name',
      'Windows listings refuse reserved device names'
    )
  end)

  H.it('refuses a native identity or rename it cannot attempt', function()
    H.assert_nil(windows.file_identity(42), 'a non-string path has no identity')

    local ok, err = windows.rename_noreplace('C:/from.txt', 'C:/to.txt', 'Linux')
    H.assert_nil(ok, 'the Win32 primitive refuses a non-Windows sysname')
    H.assert_true(tostring(err):find('atomic no-replace rename is unavailable on Linux', 1, true) ~= nil, tostring(err))
  end)

  H.it('quotes paths for PowerShell, POSIX shells, and cmd.exe', function()
    H.assert_eq(windows.shellescape_path("a'b", 'powershell.exe'), "'a''b'", 'PowerShell doubles single quotes')
    H.assert_eq(windows.shellescape_path("a'b", 'C:\\pwsh.exe'), "'a''b'", 'pwsh uses the PowerShell rule')
    H.assert_eq(windows.shellescape_path("a'b", '/bin/bash'), "'a'\\''b'", 'POSIX shells escape single quotes')
    H.assert_eq(windows.shellescape_path('a"b', 'cmd.exe'), '"a\\"b"', 'cmd.exe escapes embedded quotes')
    H.assert_eq(
      windows.shellescape_path('C:\\dir\\', 'cmd.exe'),
      '"C:\\dir\\\\"',
      'a trailing backslash is doubled so it cannot escape the closing quote'
    )
  end)

  H.it('builds a direct argv for non-cmd shells and a script for cmd.exe', function()
    local argv, script = windows.command_argv('bash', '-c', 'echo hi')
    H.assert_eq(argv, { 'bash', '-c', 'echo hi' }, 'a POSIX-style shell takes the command directly')
    H.assert_nil(script, 'no temporary script is written for a direct argv')

    local cmd_argv, cmd_script = windows.command_argv('cmd.exe', '/c', 'echo hi')
    H.assert_not_nil(cmd_script, 'cmd.exe runs through a temporary script')
    H.assert_eq(
      cmd_argv,
      { 'cmd.exe', '/d', '/c', cmd_script },
      'the script replaces the inline command so cmd.exe cannot reparse it'
    )
    H.assert_eq(vim.fn.readfile(cmd_script), { 'echo hi' }, 'the script carries the command')

    windows.cleanup_command(cmd_script)
    H.assert_nil(vim.uv.fs_stat(cmd_script), 'cleanup removes the script')
    windows.cleanup_command(nil)
  end)

  H.it('reports a cmd.exe script that cannot be created', function()
    local restore = H.stub(vim.uv, 'fs_open', function() return nil, 'EACCES: script refused' end)
    local argv, script, err = windows.command_argv('cmd.exe', '/c', 'echo hi')
    restore()

    H.assert_nil(argv, 'no argv is returned when the script cannot be written')
    H.assert_nil(script, 'no script path is reported')
    H.assert_true(tostring(err):find('EACCES: script refused', 1, true) ~= nil, tostring(err))
  end)
end)
