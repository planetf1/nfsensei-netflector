-- Action "Restart Netflector": restarts the service, which reads its configuration and the interfaces again.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local result = core.restart(nf_env.host_env(), config.load_own())
if not result.ok then
    return nf_result.fail(result.message)
end
return nf_result.ok(nil, result.message)
