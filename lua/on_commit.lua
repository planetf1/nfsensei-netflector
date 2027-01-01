-- on_config_commit: runs following every commit, whatever it changed, so it only acts on a difference: the file is
-- written if its text changed and the service is restarted to match, and the firewall sets are put right.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local cfg = config.load_own()
-- A package nobody configured reads as an empty table: there is nothing to write and nothing to check.
if type(cfg) ~= "table" or next(cfg) == nil then
    return nf_result.ok()
end

local result = core.apply(nf_env.host_env(), cfg)
if not result.ok then
    log.error("netflector: " .. result.message)
    return nf_result.fail(result.message)
end
log.info("netflector: " .. result.message)
return nf_result.ok(result, result.message)
