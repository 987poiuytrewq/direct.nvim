-- Documentation stays synchronized with runtime defaults, help tags, and refusal codes.

local H = require('tests.support.harness')

local function read_file(path)
  local file, err = io.open(path, 'r')
  H.assert_true(file ~= nil, 'open ' .. path .. ': ' .. tostring(err))
  local contents = file:read('*a')
  file:close()
  return contents
end

local function readme_defaults(readme)
  local heading = readme:find('These are the defaults:', 1, true)
  H.assert_true(heading ~= nil, 'README contains the defaults heading')
  local fence = readme:find('```lua', heading, true)
  H.assert_true(fence ~= nil, 'README defaults are in a Lua block')
  local statement = readme:find("require('direct').setup({", fence, true)
  H.assert_true(statement ~= nil, 'README defaults block calls setup()')
  local body_start = statement + #"require('direct').setup({"
  local close = readme:find('\n})', body_start, true)
  H.assert_true(close ~= nil, 'README defaults setup() call is closed')

  local chunk, err = loadstring('return {' .. readme:sub(body_start, close - 1) .. '}', '@README.md')
  H.assert_true(chunk ~= nil, 'compile README defaults block: ' .. tostring(err))
  local ok, value = pcall(chunk)
  H.assert_true(ok, 'evaluate README defaults block: ' .. tostring(value))
  return value
end

H.describe('documentation synchronization', function()
  H.it('keeps the README defaults equal to config.defaults and linked from help', function()
    -- config_spec changes the platform default while checking overrides; start
    -- from fresh defaults so this comparison remains platform-specific.
    package.loaded['direct.config'] = nil
    package.loaded['direct.config.options'] = nil
    package.loaded['direct.config.mappings'] = nil
    local defaults = require('direct.config').defaults
    local documented = readme_defaults(read_file('README.md'))
    local help = read_file('doc/direct.txt')

    H.assert_eq(
      documented.directory_separator,
      require('direct.platform').separator,
      'README evaluates the directory separator for the current platform'
    )
    for key, value in pairs(defaults) do
      H.assert_true(documented[key] ~= nil, 'README defaults include option ' .. tostring(key))
      H.assert_eq(documented[key], value, 'README default matches config.defaults for ' .. tostring(key))
      H.assert_true(
        help:find('*direct-' .. tostring(key) .. '*', 1, true) ~= nil,
        'help has a *direct-' .. tostring(key) .. '* tag'
      )
    end
    for key in pairs(documented) do
      H.assert_true(defaults[key] ~= nil, 'README has no undocumented default option ' .. tostring(key))
    end
  end)

  H.it('documents every refusal code in the help catalog', function()
    local codes = require('direct.buffer.sync_refusals').codes()
    local help = read_file('doc/direct.txt')
    local readme = read_file('README.md')

    H.assert_true(help:find('*direct-refusals*', 1, true) ~= nil, 'help exposes :help direct-refusals')
    for _, code in ipairs(codes) do
      H.assert_true(help:find(code, 1, true) ~= nil, code .. ' has a documented cause and fix')
    end
    H.assert_true(
      help:find('E-DIRECT-TREE-LIMITATION', 1, true) ~= nil,
      'help documents the intentional expanded-tree save limitation'
    )
    H.assert_true(readme:find(':help direct-refusals', 1, true) ~= nil, 'README links to the full refusal catalog')
  end)
end)
