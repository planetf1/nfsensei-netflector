-- Behavior tests for nf_core's pure parts (configuration rendering, speaker resolution, validation) and for the
-- install path against a box kept in memory. Run with: nfpack test netflector
local core = require("nf_core")

local function says(text, plain)
    if type(text) ~= "string" or not text:find(plain, 1, true) then
        error("expected the text to contain '" .. plain .. "' but it was '" .. tostring(text) .. "'", 2)
    end
end

local NEIGH = table.concat({
    "10.10.0.11 dev eth0 lladdr 02:00:00:00:00:01 REACHABLE",
    "10.10.0.12 dev eth0 lladdr 02:00:00:00:00:02 STALE",
    "10.20.0.55 dev secure lladdr 02:00:00:00:00:99 REACHABLE",
    "10.10.0.99 dev eth0 FAILED",
    "fe80::1 dev eth0 lladdr 02:00:00:00:00:03 router STALE",
}, "\n") .. "\n"

local function fake_env(overrides)
    local env = { files = {}, state = {}, running = false, commands = {} }
    function env.exec(cmd, args)
        env.commands[#env.commands + 1] = cmd
        if cmd == "uname" then
            return { ok = true, stdout = "x86_64\n" }
        end
        if cmd == "test" then
            local path = args[#args]
            return { ok = env.files[path] ~= nil }
        end
        if cmd == "sha256sum" then
            local path = args[1]
            if env.files[path] == nil then
                return { ok = false, error = "no such file" }
            end
            return { ok = true, stdout = "abc123  " .. path .. "\n" }
        end
        if cmd == "cp" then
            env.files[args[3]] = env.files[args[2]] or "binary"
            return { ok = true, stdout = "" }
        end
        if cmd == "chmod" or cmd == "rm" then
            return { ok = true, stdout = "" }
        end
        if cmd == "id" then
            return { ok = false, error = "no such user" }
        end
        if cmd == "adduser" then
            return { ok = true, stdout = "" }
        end
        if cmd == "nft" then
            return { ok = true, stdout = "" }
        end
        if cmd == "ip" then
            return { ok = true, stdout = env.neigh or NEIGH }
        end
        return { ok = false, error = "unexpected command: " .. cmd }
    end
    function env.read_text(path)
        return env.files[path]
    end
    function env.write_text(path, text)
        env.files[path] = text
        return true
    end
    function env.mkdir_p(path)
        return true
    end
    function env.remove_dir(path)
        return true
    end
    function env.service_running(name)
        return env.running
    end
    function env.service_restart(name)
        env.running = true
        return true
    end
    function env.service_stop(name)
        env.running = false
        return true
    end
    function env.state_get(key, default)
        local v = env.state[key]
        return v == nil and default or v
    end
    function env.state_set(key, value)
        env.state[key] = value
    end
    function env.state_delete(key)
        env.state[key] = nil
    end
    function env.now()
        return 1791684200
    end
    function env.version()
        return "0.51.293"
    end
    function env.core_ssdp_on()
        return false
    end
    for key, value in pairs(overrides or {}) do
        env[key] = value
    end
    return env
end

describe("render_conf", function()
    it("renders one directed reflector per interface pair, client side first, SSDP only", function()
        local conf = core.render_conf({
            run_as = "netflector",
            log_level = "info",
            interfaces = { "secure", "eth0" },
        })
        says(conf, 'user = "netflector"')
        says(conf, "[reflectors.secure_to_eth0]")
        says(conf, 'source_if = "secure"')
        says(conf, 'target_if = "eth0"')
        says(conf, "ssdp = true")
        local _, count = conf:gsub("%[reflectors%.", "")
        assert.equals(1, count)
        if conf:find("mdns = true", 1, true) then
            error("render_conf must not enable mdns", 2)
        end
        if conf:find("keep_source", 1, true) then
            error("keep_source must be off unless asked", 2)
        end
    end)

    it("renders ssdp_keep_source and bidirectional only when asked", function()
        local conf = core.render_conf({
            interfaces = { "secure", "eth0" },
            ssdp_keep_source = true,
            bidirectional = true,
        })
        says(conf, "ssdp_keep_source = true")
        says(conf, "bidirectional = true")
        local _, count = conf:gsub("%[reflectors%.", "")
        assert.equals(1, count)
    end)

    it("sanitises interface names into reflector keys", function()
        local conf = core.render_conf({ interfaces = { "eth0.20", "br-lan" } })
        says(conf, "[reflectors.eth0_20_to_br_lan]")
    end)
end)

describe("resolve_speakers", function()
    it("resolves configured MACs from the neighbor table, IPv4 only", function()
        local env = fake_env()
        local resolved = core.resolve_speakers(env, {
            device_macs = { "02:00:00:00:00:01", "02:00:00:00:00:02", "02:00:00:00:00:99" },
        })
        assert.equals(3, #resolved.ips)
        assert.equals(0, #resolved.missing)
        says(table.concat(resolved.ips, ","), "10.10.0.11")
        says(table.concat(resolved.ips, ","), "10.20.0.55")
        -- the IPv6 neighbor line for 02:00:00:00:00:03 must not produce an address
        local v6 = core.resolve_speakers(env, { device_macs = { "02:00:00:00:00:03" } })
        assert.equals(0, #v6.ips)
        assert.equals(1, #v6.missing)
    end)

    it("falls back to the last known address from state when the neighbor table is empty", function()
        local env = fake_env({ neigh = "" })
        env.state["speaker_ips"] = { ["02:00:00:00:00:01"] = "10.10.0.11" }
        local resolved = core.resolve_speakers(env, { device_macs = { "02:00:00:00:00:01", "02:00:00:00:00:06" } })
        assert.equals(1, #resolved.ips)
        assert.equals("10.10.0.11", resolved.ips[1])
        assert.equals(1, #resolved.missing)
        says(resolved.missing[1], "02:00:00:00:00:06")
    end)

    it("reads the DHCP lease file when the neighbor table has nothing", function()
        local env = fake_env({ neigh = "" })
        env.files["/var/lib/kea/kea-leases4.csv"] = table.concat({
            "address,hwaddr,client_id,valid_lifetime,expire,subnet_id",
            "10.10.0.12,02:00:00:00:00:02,01:02:00:00:00:00:02,3600,1798719999,1",
        }, "\n")
        local resolved = core.resolve_speakers(env, { device_macs = { "02:00:00:00:00:02" } })
        assert.equals(1, #resolved.ips)
        assert.equals("10.10.0.12", resolved.ips[1])
    end)
end)

describe("validate", function()
    local sound = {
        enabled = true,
        interfaces = { "secure", "eth0" },
        device_macs = { "02:00:00:00:00:01" },
        run_as = "netflector",
        log_level = "info",
    }

    it("accepts a sound configuration", function()
        assert.equals(0, #core.validate(sound, {}))
    end)

    it("refuses fewer than two interfaces", function()
        local problems = core.validate({ enabled = true, interfaces = { "secure" }, device_macs = { "02:00:00:00:00:01" } }, {})
        assert.equals(1, #problems)
        assert.equals("interfaces", problems[1].field)
    end)

    it("refuses a repeated interface (the iot lesson)", function()
        local cfg = { enabled = true, interfaces = { "secure", "iot", "iot" }, device_macs = { "02:00:00:00:00:01" } }
        local problems = core.validate(cfg, {})
        assert.equals(1, #problems)
        says(problems[1].message, "listed twice")
    end)

    it("refuses to turn on while the core Reflect SSDP is on", function()
        local problems = core.validate(sound, { core_ssdp = true, was_on = false })
        assert.equals(1, #problems)
        assert.equals("enabled", problems[1].field)
        says(problems[1].message, "one relay per protocol")
    end)

    it("allows a commit that does not turn netflector on while Reflect SSDP is on", function()
        assert.equals(0, #core.validate({ enabled = false }, { core_ssdp = true, was_on = false }))
    end)

    it("refuses an empty device list, a bad MAC and root as run_as", function()
        local empty = core.validate({ enabled = true, interfaces = { "secure", "eth0" }, device_macs = {} }, {})
        assert.equals(1, #empty)
        assert.equals("device_macs", empty[1].field)
        local bad = core.validate({
            enabled = true, interfaces = { "secure", "eth0" },
            device_macs = { "not-a-mac" }, run_as = "root",
        }, {})
        assert.equals(2, #bad)
    end)
end)

describe("generic configuration", function()
    it("prefers non-empty device_macs and falls back to the legacy key when empty", function()
        local env = fake_env()
        local both = core.resolve_speakers(env, {
            device_macs = { "02:00:00:00:00:02" },
            speaker_macs = { "02:00:00:00:00:01" },
        })
        assert.equals(1, #both.ips)
        local empty_primary = core.resolve_speakers(env, {
            device_macs = {},
            speaker_macs = { "02:00:00:00:00:01" },
        })
        assert.equals(1, #empty_primary.ips)
    end)

    it("reads the legacy speaker_macs key", function()
        local env = fake_env()
        local resolved = core.resolve_speakers(env, { speaker_macs = { "02:00:00:00:00:01" } })
        assert.equals(1, #resolved.ips)
    end)

    it("parses dnsmasq lease files as well as kea CSV", function()
        local env = fake_env({ neigh = "" })
        env.files["/var/lib/misc/dnsmasq.leases"] = "1791684200 02:00:00:00:00:01 10.10.0.11 device-1 *\n"
        local resolved = core.resolve_speakers(env, { device_macs = { "02:00:00:00:00:01" } })
        assert.equals(1, #resolved.ips)
        assert.equals("10.10.0.11", resolved.ips[1])
    end)

    it("rejects a bad event port", function()
        local problems = core.validate({
            enabled = true, interfaces = { "secure", "eth0" },
            device_macs = { "02:00:00:00:00:01" }, event_ports = { "abc" },
        }, {})
        assert.equals(1, #problems)
        assert.equals("event_ports", problems[1].field)
    end)

    it("accepts event ports in range", function()
        local problems = core.validate({
            enabled = true, interfaces = { "secure", "eth0" },
            device_macs = { "02:00:00:00:00:01" }, event_ports = { 3400, 3401 },
        }, {})
        assert.equals(0, #problems)
    end)
end)

describe("install", function()
    it("copies the bundled program, creates the account and writes a first configuration", function()
        local env = fake_env()
        env.files["/var/nfsensei/nfpack/netflector/bin/x86_64/netflector"] = "binary"
        local result = core.install(env, {
            run_as = "netflector",
            interfaces = { "secure", "eth0" },
            device_macs = { "02:00:00:00:00:01" },
        })
        assert.equals(true, result.ok)
        says(result.message, "Nothing is running")
        assert.equals(true, env.files["/usr/local/bin/netflector"] ~= nil)
        says(env.files["/var/lib/nfsensei/netflector/config.toml"], "[reflectors.secure_to_eth0]")
        assert.equals("0.18.1", env.state["program"])
    end)
end)

describe("sync_firewall", function()
    it("fills the sets from interfaces, resolved device MACs and event ports", function()
        local env = fake_env()
        local result = core.sync_firewall(env, {
            interfaces = { "secure", "eth0" },
            device_macs = { "02:00:00:00:00:01", "02:00:00:00:00:02" },
            event_ports = { 3400, 3401 },
        })
        assert.equals(true, result.ok)
        says(result.message, "2 device address(es) resolved")
        says(result.message, "event ports: 3400,3401")
        says(env.state["last_problem"], "none")
    end)

    it("leaves the event port set empty when no ports are configured", function()
        local env = fake_env()
        local result = core.sync_firewall(env, {
            interfaces = { "secure", "eth0" },
            device_macs = { "02:00:00:00:00:01" },
        })
        assert.equals(true, result.ok)
        says(result.message, "event ports: none")
    end)
end)
