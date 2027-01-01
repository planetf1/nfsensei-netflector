-- on_check (scheduled every 10 minutes): re-resolve the device MACs to their current addresses and refill the
-- firewall sets, so a DHCP lease change is picked up without waiting for the next commit. Failures are logged,
-- never raised: a schedule must not break the box.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local cfg = config.load_own()
if type(cfg) ~= "table" or cfg.enabled ~= true then
    return nf_result.ok()
end

local result = core.refresh(nf_env.host_env(), cfg)
if not result.ok then
    log.warn("netflector: scheduled refresh failed: " .. result.message)
    return nf_result.ok()
end
log.info("netflector: scheduled refresh: " .. result.message)
return nf_result.ok(result, result.message)
