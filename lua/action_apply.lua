-- Action "Apply settings": writes the configuration the settings make and puts the firewall sets in step.
-- It does not start the service: that is the operator's separate step.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local result = core.apply(nf_env.host_env(), config.load_own())
if not result.ok then
    return nf_result.fail(result.message)
end
return nf_result.ok(nil, result.message)
