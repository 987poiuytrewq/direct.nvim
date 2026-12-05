local H = require('tests.support.harness')

local function policy_module() return dofile(vim.fs.joinpath(vim.fn.getcwd(), 'scripts/coverage/policy.lua')) end

H.describe('LuaCov coverage policy report', function()
  H.it('normalizes absolute and Windows paths relative to the repository', function()
    local policy = policy_module()
    H.assert_eq(policy.normalize_path('/checkout/project/lua/direct/a.lua', '/checkout/project'), 'lua/direct/a.lua')
    H.assert_eq(policy.normalize_path('C:\\work\\repo\\plugin\\direct.lua', 'C:\\work\\repo'), 'plugin/direct.lua')
  end)

  H.it('calculates coverage percentages consistently with LuaCov', function()
    local policy = policy_module()
    H.assert_eq(policy.coverage_percent(0, 0), 100)
    H.assert_eq(policy.coverage_percent(9, 1), 90)
    H.assert_eq(policy.coverage_percent(3, 1), 75)
  end)

  H.it('keeps only adapter implementations applicable to each platform', function()
    local policy = policy_module()
    local sources = {
      'lua/direct/platform/posix.lua',
      'lua/direct/platform/linux.lua',
      'lua/direct/platform/darwin.lua',
      'lua/direct/platform/windows.lua',
      'lua/direct/ordinary.lua',
    }
    local linux = policy.applicable_sources(sources, 'Linux')
    local macos = policy.applicable_sources(sources, 'macOS-stable')
    local windows = policy.applicable_sources(sources, 'Windows')
    H.assert_true(linux['lua/direct/platform/posix.lua'])
    H.assert_true(linux['lua/direct/platform/linux.lua'])
    H.assert_nil(linux['lua/direct/platform/darwin.lua'])
    H.assert_true(macos['lua/direct/platform/posix.lua'])
    H.assert_true(macos['lua/direct/platform/darwin.lua'])
    H.assert_nil(macos['lua/direct/platform/linux.lua'])
    H.assert_true(windows['lua/direct/platform/windows.lua'])
    H.assert_nil(windows['lua/direct/platform/posix.lua'])
    H.assert_true(windows['lua/direct/ordinary.lua'])
  end)

  H.it('renders lowest-first Markdown with per-file policy status', function()
    local policy = policy_module()
    local result, err = policy.evaluate(
      {
        file_floor = 90,
        platforms = { Linux = { total_floor = 50, measured_total = 60 } },
      },
      'Linux',
      {
        ['lua/direct/low.lua'] = { hits = 19, missed = 1 },
        ['lua/direct/high.lua'] = { hits = 39, missed = 1 },
      },
      { 'lua/direct/low.lua', 'lua/direct/high.lua' }
    )
    H.assert_nil(err)
    local report = policy.markdown(result)
    H.assert_true(report:find('Total: **96.67%', 1, true) ~= nil)
    H.assert_true(report:find('| `lua/direct/low.lua` | 19 | 1 | 95.00% | pass |', 1, true) ~= nil)
    H.assert_true(report:find('| `lua/direct/high.lua` | 39 | 1 | 97.50% | pass |', 1, true) ~= nil)
    H.assert_true(report:find('**Policy: PASS**', 1, true) ~= nil)
    H.assert_true(report:find('lua/direct/low.lua') < report:find('lua/direct/high.lua'))
  end)

  H.it('renders policy failures prominently in Markdown', function()
    local policy = policy_module()
    local result, err = policy.evaluate({
      file_floor = 90,
      platforms = { Linux = { total_floor = 95, measured_total = 98 } },
    }, 'Linux', { ['lua/direct/a.lua'] = { hits = 8, missed = 2 } }, { 'lua/direct/a.lua' })
    H.assert_nil(err)
    local report = policy.markdown(result)
    H.assert_true(report:find('**Policy: FAIL**', 1, true) ~= nil)
    H.assert_true(report:find('### Policy failures', 1, true) ~= nil)
    H.assert_true(report:find('lua/direct/a.lua: 80.00% is below the 90.00% floor', 1, true) ~= nil)
    H.assert_true(report:find('total coverage 80.00% is below the 95.00% platform floor', 1, true) ~= nil)
  end)

  H.it('counts never-loaded tracked modules as zero and excludes other platforms', function()
    local policy = policy_module()
    local result, err = policy.evaluate(
      {
        file_floor = 90,
        platforms = { Linux = { total_floor = 50, measured_total = 60 } },
      },
      'Linux',
      {
        ['lua/direct/covered.lua'] = { hits = 99, missed = 1 },
        ['lua/direct/platform/darwin.lua'] = { hits = 0, missed = 100 },
      },
      {
        'lua/direct/covered.lua',
        'lua/direct/never_loaded.lua',
        'lua/direct/platform/darwin.lua',
        'lua/direct/platform/posix.lua',
        'lua/direct/platform/linux.lua',
      }
    )
    H.assert_nil(err)
    local by_path = {}
    for _, row in ipairs(result.rows) do
      by_path[row.path] = row
    end
    H.assert_eq(by_path['lua/direct/never_loaded.lua'].coverage, 100)
    H.assert_nil(by_path['lua/direct/platform/darwin.lua'])
    H.assert_eq(by_path['lua/direct/platform/posix.lua'].coverage, 100)
    H.assert_eq(by_path['lua/direct/platform/linux.lua'].coverage, 100)
  end)

  H.it('fails each applicable file below its floor and a total below its platform floor', function()
    local policy = policy_module()
    local result = policy.evaluate(
      {
        file_floor = 90,
        platforms = { Linux = { total_floor = 95, measured_total = 98 } },
      },
      'Linux',
      {
        ['lua/direct/a.lua'] = { hits = 8, missed = 2 },
        ['lua/direct/b.lua'] = { hits = 9, missed = 1 },
      },
      { 'lua/direct/a.lua', 'lua/direct/b.lua' }
    )
    H.assert_true(#result.errors == 2, 'one file and total each fail')
    H.assert_true(result.errors[1]:find('lua/direct/a.lua', 1, true) ~= nil)
    H.assert_true(result.errors[2]:find('total coverage', 1, true) ~= nil)
  end)

  H.it('rejects baseline regressions but permits floors to rise', function()
    local check = policy_module().check_baseline_transition
    local previous = {
      file_floor = 90,
      source_roots = { 'lua/direct', 'plugin' },
      platforms = {
        Linux = { total_floor = 87.5 },
        Windows = { total_floor = 87.4 },
      },
    }
    local improved = {
      file_floor = 91,
      source_roots = { 'lua/direct', 'plugin' },
      platforms = {
        Linux = { total_floor = 87.6 },
        Windows = { total_floor = 87.5 },
      },
    }
    H.assert_eq(#check(previous, improved), 0)

    local weakened = {
      file_floor = 89,
      source_roots = { 'lua/direct' },
      platforms = {
        Linux = { total_floor = 87.4 },
      },
    }
    local errors = check(previous, weakened)
    H.assert_eq(#errors, 4)
    H.assert_true(errors[1]:find('file floor decreased', 1, true) ~= nil)
    H.assert_true(errors[2]:find('source root was removed', 1, true) ~= nil)
    H.assert_true(errors[3]:find('platform profile', 1, true) ~= nil)
    H.assert_true(errors[4]:find('total floor decreased', 1, true) ~= nil)
  end)

  H.it('allows retiring a platform profile only while its OS keeps another', function()
    local check = policy_module().check_baseline_transition
    local function baseline(platforms)
      local profiles = {}
      for _, platform in ipairs(platforms) do
        profiles[platform] = { total_floor = 87.5 }
      end
      return { file_floor = 90, source_roots = { 'lua/direct' }, platforms = profiles }
    end
    local previous = baseline({ 'Linux', 'macOS', 'macOS-stable', 'Windows', 'Windows-stable' })

    H.assert_eq(#check(previous, baseline({ 'Linux', 'macOS-stable', 'Windows-stable' })), 0)

    local errors = check(previous, baseline({ 'Linux', 'Windows', 'Windows-stable' }))
    H.assert_eq(errors, {
      'coverage baseline removed platform profile "macOS", the last profile for "macOS"',
      'coverage baseline removed platform profile "macOS-stable", the last profile for "macOS"',
    })
  end)
end)
