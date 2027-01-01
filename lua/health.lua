-- health: healthy while the service runs; unhealthy, with the reason, while it does not; disabled if the package is off.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local status, reason = core.health(nf_env.host_env(), config.load_own())
return nf_result.health(status, reason)
