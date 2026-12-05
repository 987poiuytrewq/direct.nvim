local M = {}

local ReporterBase
do
  local ok, reporter = pcall(require, 'luacov.reporter')
  if ok then ReporterBase = reporter.ReporterBase end
end

local function normalize_path(path, root)
  path = path:gsub('\\', '/')
  root = root:gsub('\\', '/'):gsub('/+$', '')
  if path:sub(1, #root + 1) == root .. '/' then path = path:sub(#root + 2) end
  if path:sub(1, 2) == './' then path = path:sub(3) end
  return path
end

local function coverage_percent(hits, missed)
  local total = hits + missed
  if total == 0 then return 100 end
  return hits / total * 100
end

local function applicable_sources(source_files, platform)
  local excluded
  local name = platform:lower()
  if name:match('^windows') then
    excluded = {
      ['lua/direct/platform/posix.lua'] = true,
      ['lua/direct/platform/linux.lua'] = true,
      ['lua/direct/platform/darwin.lua'] = true,
    }
  elseif name:match('^linux') then
    excluded = {
      ['lua/direct/platform/windows.lua'] = true,
      ['lua/direct/platform/darwin.lua'] = true,
    }
  else
    excluded = {
      ['lua/direct/platform/windows.lua'] = true,
      ['lua/direct/platform/linux.lua'] = true,
    }
  end

  local result = {}
  for _, path in ipairs(source_files) do
    path = path:gsub('\\', '/')
    if not excluded[path] then result[path] = true end
  end
  return result
end

local function read_policy(path)
  local file, err = io.open(path, 'rb')
  if not file then return nil, err end
  local contents = file:read('*a')
  file:close()
  local ok, decoded = pcall(vim.json.decode, contents)
  if not ok then return nil, decoded end
  return decoded
end

local function tracked_sources(root, roots)
  local args = { 'git', '-C', root, 'ls-files', '-z', '--' }
  for _, source_root in ipairs(roots) do
    args[#args + 1] = source_root
  end
  local result = vim.system(args, { text = false }):wait()
  if result.code ~= 0 then return nil, result.stderr or 'git ls-files failed' end

  local sources = {}
  for path in (result.stdout or ''):gmatch('([^%z]+)') do
    if path:match('%.lua$') then sources[#sources + 1] = path:gsub('\\', '/') end
  end
  table.sort(sources)
  return sources
end

local function current_platform()
  local override = vim.env.COVERAGE_PLATFORM
  if override and override ~= '' then return override end
  local system = (vim.uv or vim.loop).os_uname().sysname
  if system == 'Darwin' then return 'macOS' end
  if system == 'Windows_NT' then return 'Windows' end
  return system
end

local function repository_root()
  local source = debug.getinfo(1, 'S').source:gsub('^@', '')
  local absolute = vim.fn.fnamemodify(source, ':p')
  -- This file is scripts/coverage/policy.lua.
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(absolute)))
end

local function is_policy_path(path)
  return path:match('^lua/direct/') or path:match('^plugin/') or path:match('^ftplugin/')
end

local function evaluate(policy, platform, files, source_files)
  local profile = policy.platforms and policy.platforms[platform]
  if type(profile) ~= 'table' then return nil, 'no coverage baseline configured for platform ' .. platform end

  local file_floor = tonumber(policy.file_floor)
  local total_floor = tonumber(profile.total_floor)
  local measured_total = tonumber(profile.measured_total)
  if
    not file_floor
    or not total_floor
    or not measured_total
    or file_floor <= 0
    or file_floor > 100
    or total_floor < 0
    or total_floor >= measured_total
  then
    return nil, 'invalid coverage thresholds for platform ' .. platform
  end

  local applicable = applicable_sources(source_files, platform)
  for path in pairs(applicable) do
    if is_policy_path(path) then
      if not files[path] then files[path] = { hits = 0, missed = 0 } end
    end
  end

  local rows, total_hits, total_missed = {}, 0, 0
  for path, stats in pairs(files) do
    if applicable[path] and is_policy_path(path) then
      local row = { path = path, hits = stats.hits, missed = stats.missed }
      row.coverage = coverage_percent(row.hits, row.missed)
      rows[#rows + 1] = row
      total_hits = total_hits + row.hits
      total_missed = total_missed + row.missed
    end
  end
  table.sort(rows, function(a, b)
    if a.coverage == b.coverage then return a.path < b.path end
    return a.coverage < b.coverage
  end)

  local errors = {}
  for _, row in ipairs(rows) do
    if row.coverage < file_floor then
      errors[#errors + 1] = ('%s: %.2f%% is below the %.2f%% floor'):format(row.path, row.coverage, file_floor)
    end
  end
  local total = coverage_percent(total_hits, total_missed)
  if total < total_floor then
    errors[#errors + 1] = ('total coverage %.2f%% is below the %.2f%% platform floor'):format(total, total_floor)
  end

  return {
    platform = platform,
    file_floor = file_floor,
    total_floor = total_floor,
    measured_total = measured_total,
    rows = rows,
    total_hits = total_hits,
    total_missed = total_missed,
    total_coverage = total,
    errors = errors,
  }
end

local function markdown(result)
  local lines = {
    ('## Lua coverage (%s)'):format(result.platform),
    '',
    (#result.errors == 0 and '**Policy: PASS**' or '**Policy: FAIL**'),
    '',
    ('Total: **%.2f%%** (floor %.2f%%; recorded baseline %.2f%%)'):format(
      result.total_coverage,
      result.total_floor,
      result.measured_total
    ),
    '',
  }
  if #result.errors > 0 then
    lines[#lines + 1] = '### Policy failures'
    lines[#lines + 1] = ''
    for _, failure in ipairs(result.errors) do
      lines[#lines + 1] = ('- %s'):format(failure)
    end
    lines[#lines + 1] = ''
  end
  lines[#lines + 1] = '| File | Hits | Missed | Coverage | Policy |'
  lines[#lines + 1] = '|---|---:|---:|---:|---|'
  for _, row in ipairs(result.rows) do
    local path = tostring(row.path):gsub('|', '\\|'):gsub('`', '&#96;')
    local state = row.coverage < result.file_floor and 'below floor' or 'pass'
    lines[#lines + 1] = ('| `%s` | %d | %d | %.2f%% | %s |'):format(path, row.hits, row.missed, row.coverage, state)
  end
  return table.concat(lines, '\n') .. '\n'
end

local PolicyReporter = setmetatable({}, ReporterBase or {})
PolicyReporter.__index = PolicyReporter

function PolicyReporter:new(config)
  if not ReporterBase then return nil, 'LuaCov is not installed; run make coverage-deps' end
  local instance, err = ReporterBase.new(self, config)
  if not instance then return nil, err end

  local root = repository_root()
  local policy, policy_err = read_policy(vim.fs.joinpath(root, 'scripts/coverage/baseline.json'))
  if not policy then
    ReporterBase.close(instance)
    return nil, 'cannot read coverage baseline: ' .. tostring(policy_err)
  end

  local sources, sources_err = tracked_sources(root, policy.source_roots or {})
  if not sources then
    ReporterBase.close(instance)
    return nil, 'cannot inventory source files: ' .. tostring(sources_err)
  end
  local applicable = applicable_sources(sources, current_platform())
  instance._root = root
  instance._policy = policy
  instance._platform = current_platform()
  instance._applicable = applicable
  instance._source_files = sources
  instance._measured_files = {}
  for _, source in ipairs(sources) do
    if applicable[source] then instance._measured_files[source] = { hits = 0, missed = 0 } end
  end
  return instance
end

function PolicyReporter.on_start()
  -- Keep the 0/0 rows seeded in new(); untouched sources count as zero hit lines.
end

function PolicyReporter:on_new_file(filename) self._current_file = normalize_path(filename, self._root) end

function PolicyReporter:on_file_error(filename, kind, message)
  local relative = normalize_path(filename, self._root)
  if self._applicable[relative] then io.stderr:write(('Could not %s %s: %s\n'):format(kind, filename, message)) end
end

function PolicyReporter.on_empty_line() end

function PolicyReporter.on_mis_line() end

function PolicyReporter.on_hit_line() end

function PolicyReporter:on_end_file(_, hits, missed)
  self._measured_files[self._current_file] = { hits = hits, missed = missed }
end

function PolicyReporter:on_end()
  local result, err = evaluate(self._policy, self._platform, self._measured_files, self._source_files)
  self._result = result or { errors = { err or 'coverage evaluation failed' } }
end

function PolicyReporter:run()
  ReporterBase.run(self)
  local result = self._result
  if not result then
    result = { errors = { 'coverage reporter did not produce a result' } }
    self._result = result
  end
  local md = markdown(result)
  local written, reporter_write_err = pcall(self.write, self, md)
  if not written then
    result.errors[#result.errors + 1] = 'cannot write LuaCov report: ' .. tostring(reporter_write_err)
  end
  local file, err = io.open(vim.fs.joinpath(self._root, 'coverage/summary.md'), 'wb')
  if file then
    local wrote, file_write_err = file:write(md)
    local closed, close_err = file:close()
    if not wrote or not closed then
      result.errors[#result.errors + 1] = 'cannot write coverage Markdown: ' .. tostring(file_write_err or close_err)
    end
  else
    result.errors[#result.errors + 1] = 'cannot write coverage Markdown: ' .. tostring(err)
  end
  if vim.env.GITHUB_STEP_SUMMARY and vim.env.GITHUB_STEP_SUMMARY ~= '' then
    local summary, summary_err = io.open(vim.env.GITHUB_STEP_SUMMARY, 'ab')
    if summary then
      local wrote, summary_write_err = summary:write(md)
      local closed, close_err = summary:close()
      if not wrote or not closed then
        result.errors[#result.errors + 1] = 'cannot append GitHub step summary: '
          .. tostring(summary_write_err or close_err)
      end
    else
      result.errors[#result.errors + 1] = 'cannot append GitHub step summary: ' .. tostring(summary_err)
    end
  end
  for _, failure in ipairs(result.errors) do
    io.stderr:write('coverage policy error: ' .. failure .. '\n')
  end
end

function PolicyReporter:close()
  local failed = self._result and #self._result.errors > 0
  ReporterBase.close(self)
  if failed then os.exit(1) end
end

--- The OS a profile name covers: "macOS-stable" covers "macOS".
local function platform_os(platform) return (tostring(platform):match('^[^-]+')) end

local function check_baseline_transition(previous, current)
  local errors = {}
  if type(previous) ~= 'table' or type(current) ~= 'table' then
    return { 'coverage baseline must contain JSON objects' }
  end
  local previous_floor = tonumber(previous.file_floor)
  local current_floor = tonumber(current.file_floor)
  if not previous_floor or not current_floor then return { 'coverage baseline has an invalid file_floor' } end
  if current_floor < previous_floor then
    errors[#errors + 1] = ('file floor decreased from %.2f%% to %.2f%%'):format(previous_floor, current_floor)
  end

  local previous_roots = {}
  if type(previous.source_roots) ~= 'table' or type(current.source_roots) ~= 'table' then
    return { 'coverage baseline source_roots must be arrays' }
  end
  for _, roots in ipairs({ previous.source_roots, current.source_roots }) do
    local count, maximum = 0, 0
    for key in pairs(roots) do
      if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then
        return { 'coverage baseline source_roots must be arrays' }
      end
      count = count + 1
      maximum = math.max(maximum, key)
    end
    if count ~= maximum then return { 'coverage baseline source_roots must be arrays' } end
  end
  for _, root in ipairs(previous.source_roots) do
    previous_roots[root] = true
  end
  local current_roots = {}
  for _, root in ipairs(current.source_roots) do
    current_roots[root] = true
  end
  for root in pairs(previous_roots) do
    if not current_roots[root] then errors[#errors + 1] = 'coverage source root was removed: ' .. root end
  end

  local previous_platforms = previous.platforms or {}
  local current_platforms = current.platforms or {}
  if type(previous_platforms) ~= 'table' or type(current_platforms) ~= 'table' then
    errors[#errors + 1] = 'coverage baseline platforms must be objects'
    return errors
  end
  -- A profile may be retired when CI stops running that job, as long as the
  -- same OS keeps another profile: its OS-specific modules then still have a
  -- floor. Removing an OS's last profile would drop that enforcement.
  local current_os = {}
  for platform in pairs(current_platforms) do
    current_os[platform_os(platform)] = true
  end
  for platform in pairs(previous_platforms) do
    if not current_platforms[platform] and not current_os[platform_os(platform)] then
      errors[#errors + 1] = ('coverage baseline removed platform profile %q, the last profile for %q'):format(
        platform,
        platform_os(platform)
      )
    end
  end
  for platform in pairs(current_platforms) do
    if not previous_platforms[platform] then
      errors[#errors + 1] = ('coverage baseline added platform profile %q'):format(platform)
    end
  end
  for platform, previous_profile in pairs(previous_platforms) do
    local current_profile = current_platforms[platform]
    if current_profile then
      if type(previous_profile) ~= 'table' or type(current_profile) ~= 'table' then
        errors[#errors + 1] = ('coverage baseline has an invalid platform profile for %q'):format(platform)
      else
        local old_total = tonumber(previous_profile.total_floor)
        local new_total = tonumber(current_profile.total_floor)
        if not old_total or not new_total then
          errors[#errors + 1] = ('coverage baseline has an invalid total_floor for %q'):format(platform)
        elseif new_total < old_total then
          errors[#errors + 1] = ('%s: total floor decreased from %.2f%% to %.2f%%'):format(
            platform,
            old_total,
            new_total
          )
        end
      end
    end
  end
  for platform in pairs(current_platforms) do
    if not previous_platforms[platform] then
      errors[#errors + 1] = ('coverage baseline added platform profile %q'):format(platform)
    end
  end
  local order = {
    ['file floor decreased'] = 1,
    ['source root was removed'] = 2,
    ['coverage baseline removed platform profile'] = 3,
    ['coverage baseline added platform profile'] = 4,
    ['total floor decreased'] = 5,
  }
  local function rank(message)
    for pattern, value in pairs(order) do
      if message:find(pattern, 1, true) then return value end
    end
    return 5
  end
  table.sort(errors, function(left, right)
    local left_rank, right_rank = rank(left), rank(right)
    if left_rank == right_rank then return left < right end
    return left_rank < right_rank
  end)
  return errors
end

M.normalize_path = normalize_path
M.coverage_percent = coverage_percent
M.applicable_sources = applicable_sources
M.check_baseline_transition = check_baseline_transition
M.evaluate = evaluate
M.markdown = markdown
M.PolicyReporter = PolicyReporter

return M
