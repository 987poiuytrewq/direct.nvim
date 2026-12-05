local config = {}
for key, value in pairs(_G) do
  config[key] = value
end
local ok, err = require('luacov.util').load_config('.luacov', config)
if not ok then error(('cannot load .luacov (%s): %s'):format(err, tostring(config))) end
config.runreport = false
return config
