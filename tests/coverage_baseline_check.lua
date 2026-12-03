local this_file = debug.getinfo(1, 'S').source:gsub('^@', '')
local tests_dir = vim.fs.dirname(vim.fn.fnamemodify(this_file, ':p'))
local policy = dofile(vim.fs.joinpath(tests_dir, 'coverage_policy.lua'))

local function read_json(path)
  local file, err = io.open(path, 'rb')
  if not file then error(err) end
  local contents = file:read('*a')
  local closed, close_err = file:close()
  if not closed then error(close_err) end
  return vim.json.decode(contents)
end

local errors = policy.check_baseline_transition(read_json(arg[1]), read_json(arg[2]))
if #errors > 0 then
  for _, message in ipairs(errors) do
    io.stderr:write('coverage baseline error: ' .. message .. '\n')
  end
  os.exit(1)
end

print('coverage baseline only improves')
