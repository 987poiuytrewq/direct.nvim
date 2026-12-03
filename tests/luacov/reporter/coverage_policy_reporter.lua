return {
  report = function()
    local tests_dir = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:gsub('^@', ''), ':p'))
    package.path = table.concat({
      vim.fs.joinpath(tests_dir, '../../?.lua'),
      vim.fs.joinpath(tests_dir, '../../?/init.lua'),
      vim.fs.joinpath(tests_dir, '../../../?.lua'),
      package.path,
    }, ';')
    local policy = require('coverage_policy')
    local instance, err = policy.PolicyReporter:new(assert(require('luacov.runner').load_config()))
    if not instance then error(err) end
    instance:run()
    instance:close()
  end,
}
