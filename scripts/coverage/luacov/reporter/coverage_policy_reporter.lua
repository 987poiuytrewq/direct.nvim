local reporter = require('luacov.reporter')

local M = {}

function M.report()
  local policy_path = vim.fs.joinpath(vim.fn.getcwd(), 'scripts/coverage/policy.lua')
  local policy = dofile(policy_path)
  reporter.report(policy.PolicyReporter)
end

return M
