-- stats: everything the Status tab and the dashboard tile show. Every key is always set.
local nf_result = require("nf_result")
local core = require("nf_core")
local nf_env = require("nf_env")

return nf_result.stats(core.snapshot(nf_env.host_env(), config.load_own()))
