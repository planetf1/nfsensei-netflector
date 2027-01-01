-- before_commit interceptor: refuses a commit that leaves the settings unusable, naming the field, or that turns
-- netflector on while the core mDNS Repeater's Reflect SSDP is on (one relay per protocol, UDP 1900).
--
-- form.get() reads from the config being committed, and config.get() reads the same candidate.
local nf_result = require("nf_result")
local nf_state = require("nf_state")
local core = require("nf_core")
local nf_env = require("nf_env")

local KEYS = { "enabled", "interfaces", "log_level", "device_macs", "speaker_macs", "event_ports", "run_as", "ssdp_keep_source", "bidirectional" }

local raw = {}
for _, key in ipairs(KEYS) do
    raw[key] = form.get(key)
end

-- CLI-driven commits (config load + commit) may not populate form; fall back to reading the candidate's own
-- section so the one-relay-per-protocol guard still fires. config.get reads the candidate being committed.
if raw.enabled == nil then
    local own = nil
    local ok, section = pcall(function() return config.load_own() end)
    if ok and type(section) == "table" then
        own = section
    end
    if type(own) == "table" then
        for _, key in ipairs(KEYS) do
            if raw[key] == nil then
                raw[key] = own[key]
            end
        end
    end
end

-- The repeater's page applies on save and never goes through a commit, so Reflect SSDP can be on while netflector
-- already is. A commit that does not turn netflector on is not the one to refuse (refusing it locks out every
-- unrelated change).
local was_on = nf_state.get("on", false) == true
local core_ssdp = nf_env.host_env().core_ssdp_on()

local problems = core.validate(raw, { core_ssdp = core_ssdp and not was_on, was_on = was_on })
if #problems > 0 then
    return nf_result.validation(problems[1].field, problems[1].message)
end
return true
