-- Targeted coverage for the POSIX rename primitive's refusal paths.
-- The real syscalls are exercised by filesystem specs; these tests stand in for
-- errno and declaration paths that are hard to provoke on a healthy host.
local H = require('tests.support.harness')

local function load_posix_with(fake_ffi)
  local saved_posix = package.loaded['direct.platform.posix']
  local saved_ffi = package.loaded['ffi']
  package.loaded['direct.platform.posix'] = nil
  package.loaded['ffi'] = fake_ffi
  local posix = require('direct.platform.posix')
  return posix, function()
    package.loaded['direct.platform.posix'] = saved_posix
    package.loaded['ffi'] = saved_ffi
  end
end

local function load_platform_module(name, fake_ffi)
  local module_name = 'direct.platform.' .. name
  local saved_module = package.loaded[module_name]
  local saved_ffi = package.loaded['ffi']
  package.loaded[module_name] = nil
  package.loaded['ffi'] = fake_ffi
  local module = require(module_name)
  return module, function()
    package.loaded[module_name] = saved_module
    package.loaded['ffi'] = saved_ffi
  end
end

local function fake_ffi(errno, rename_result)
  return {
    cdef = function() return true end,
    typeof = function() return true end,
    errno = function() return errno end,
    string = function() return 'simulated strerror' end,
    C = {
      renamex_np = function() return rename_result end,
      renameat2 = function() return rename_result end,
      strerror = function() return 'simulated' end,
    },
  }
end

H.describe('POSIX rename primitive refusals', function()
  H.it('reports unavailable FFI declarations instead of attempting a rename', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local loaded, restore = load_platform_module('darwin', {
      cdef = function() error('declarations missing') end,
      typeof = function() error('declarations missing') end,
      C = {},
    })
    local ok, err = loaded.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_nil(ok, 'the rename is refused')
    H.assert_true(tostring(err):find('atomic no-replace rename is unavailable', 1, true) ~= nil, 'the refusal explains the missing primitive: ' .. tostring(err))
  end)

  H.it('uses renameat2 for a Linux no-replace rename', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local called
    local fake = fake_ffi(0, 0)
    fake.C.renameat2 = function(olddirfd, oldpath, newdirfd, newpath, flags)
      called = { olddirfd, oldpath, newdirfd, newpath, flags }
      return 0
    end
    local linux, restore = load_platform_module('linux', fake)
    local ok, err = linux.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_true(ok == true, 'the rename primitive succeeds: ' .. tostring(err))
    H.assert_eq(called, { -100, '/unused/source', -100, '/unused/destination', 0x00000001 })
  end)

  H.it('returns Linux syscall errors and classifies unsupported errno', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local fake = fake_ffi(95, -1)
    local linux, restore = load_platform_module('linux', fake)
    local ok, err, code = linux.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_nil(ok)
    H.assert_true(tostring(err):find('safe no-replace renames', 1, true) ~= nil)
    H.assert_eq(code, 'ENOREPLACE')
  end)

  H.it('uses errno text fallback when strerror raises on Linux', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local fake = fake_ffi(13, -1)
    fake.string = function() error('strerror unavailable') end
    local linux, restore = load_platform_module('linux', fake)
    local ok, err, code = linux.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_nil(ok)
    H.assert_eq(err, 'errno 13')
    H.assert_eq(code, 13)
  end)

  H.it('reports Linux syscall invocation failures without raising', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local fake = fake_ffi(0, -1)
    fake.C.renameat2 = function() error('renameat2 unavailable') end
    local linux, restore = load_platform_module('linux', fake)
    local ok, err = linux.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_nil(ok)
    H.assert_true(tostring(err):find('renameat2 unavailable', 1, true) ~= nil)
  end)

  H.it('uses renamex_np for a Darwin no-replace rename', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local called
    local fake = fake_ffi(0, 0)
    fake.C.renamex_np = function(src, dst, flags)
      called = { src, dst, flags }
      return 0
    end
    local darwin, restore = load_platform_module('darwin', fake)
    local ok, err = darwin.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_true(ok == true, 'the rename primitive succeeds: ' .. tostring(err))
    H.assert_eq(called, { '/unused/source', '/unused/destination', 0x00000004 })
  end)

  H.it('keeps Linux and Darwin unsupported errno classification separate', function()
    local linux = require('direct.platform.linux')
    local darwin = require('direct.platform.darwin')

    H.assert_true(linux.is_unsupported_rename_errno(38), 'Linux recognizes ENOSYS')
    H.assert_false(darwin.is_unsupported_rename_errno(38), 'Darwin does not inherit Linux ENOSYS')
    H.assert_true(darwin.is_unsupported_rename_errno(45), 'Darwin recognizes ENOTSUP')
    H.assert_false(linux.is_unsupported_rename_errno(45), 'Linux does not inherit Darwin ENOTSUP')
  end)

  H.it('surfaces EXDEV so callers can fall back to a copy', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local posix, restore = load_platform_module('darwin', fake_ffi(18, -1))
    local ok, err, code = posix.rename_noreplace('/unused/source', '/unused/destination', 'Darwin')
    restore()

    H.assert_nil(ok, 'the rename is refused')
    H.assert_true(tostring(err):find('EXDEV', 1, true) ~= nil, 'the error names EXDEV: ' .. tostring(err))
    H.assert_eq(code, 'EXDEV', 'the caller receives the cross-device code')
  end)

  H.it('returns an unrelated errno for a genuine failure', function()
    if H.is_windows() then H.skip('POSIX platform module') end
    local darwin, restore = load_platform_module('darwin', fake_ffi(5, -1))
    local ok, err, code = darwin.rename_noreplace('/unused/source', '/unused/destination')
    restore()

    H.assert_nil(ok, 'the rename is refused')
    H.assert_eq(err, 'simulated strerror', 'the strerror text is reported')
    H.assert_eq(code, 5, 'the raw errno is returned for caller classification')
  end)
end)
