-- daemon_start: following a boot the firewall sets are empty (the ruleset is built from the saved configuration,
-- which holds the sets but not what was in them), so they are filled again.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local cfg = config.load_own()
if type(cfg) ~= "table" or next(cfg) == nil then
    return nf_result.ok()
end
local result = core.boot(nf_env.host_env(), cfg)
if not result.ok then
    log.error("netflector: " .. result.message)
    return nf_result.fail(result.message)
end
log.info("netflector: " .. result.message)
return nf_result.ok(result, result.message)
