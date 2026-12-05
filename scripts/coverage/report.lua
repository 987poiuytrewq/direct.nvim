-- Generate and enforce the project's Markdown coverage policy report.
local this_file = debug.getinfo(1, 'S').source:gsub('^@', '')
local this_abs = vim.fn.fnamemodify(this_file, ':p')
local coverage_dir = vim.fs.dirname(this_abs)
local root = vim.fs.dirname(vim.fs.dirname(coverage_dir))
local rocks_lua = vim.fs.joinpath(root, '.rocks', 'share', 'lua', '5.1')

package.path = table.concat({
  vim.fs.joinpath(coverage_dir, '?.lua'),
  vim.fs.joinpath(root, 'lua', '?.lua'),
  vim.fs.joinpath(root, 'lua', '?', 'init.lua'),
  vim.fs.joinpath(root, '?.lua'),
  vim.fs.joinpath(root, '?', 'init.lua'),
  rocks_lua .. '/?.lua',
  rocks_lua .. '/?/init.lua',
  package.path,
}, ';')

local runner = require('luacov.runner')
local config = runner.load_config()
config.reporter = 'coverage_policy_reporter'
config.reportfile = vim.fs.joinpath(root, 'coverage', 'summary.md')
runner.run_report(config)
