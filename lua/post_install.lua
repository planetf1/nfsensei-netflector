-- post_install: put the program on the box, create its account and write a first configuration. Nothing is started:
-- the package installs switched off (defaults.yaml).
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

local result = core.install(nf_env.host_env(), config.load_own())
if not result.ok then
    log.error("netflector: " .. result.message)
    return nf_result.fail(result.message)
end
log.info("netflector: " .. result.message)
return nf_result.ok(nil, result.message)
