-- pre_remove: stop the service, empty the firewall sets and take away what the package wrote and copied.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local result = core.uninstall(nf_env.host_env())
log.info("netflector: " .. result.message)
return nf_result.ok(nil, result.message)
