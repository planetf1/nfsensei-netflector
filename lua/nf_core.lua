-- nf_core: what the netflector package does on a box: put the bundled program there, write the configuration its
-- settings make, keep the supervised service in step with it, let SSDP in on those interfaces and from the
-- speakers, and report it. The hooks are thin wrappers around the functions here.
--
-- Speakers are configured by MAC address (stable) and resolved to their current IPv4 addresses dynamically, so no
-- fixed IPs are needed: the neighbor table first, then the DHCP lease file, then the last known address kept in
-- state (so a boot with an empty neighbor table does not drop the rule).
--
-- The environment `env` is nf_env.host_env() on a real box; the tests pass a table with the same functions:
--
--   env.exec(cmd, args)            -> { ok = true, stdout } | { ok = false, error }
--   env.read_text(path)            -> the text, or nil if there is none
--   env.write_text(path, text)     -> true | false, error
--   env.mkdir_p(path)              -> true | false, error
--   env.remove_dir(path)           -> true | false, error
--   env.service_running(name)      -> boolean
--   env.service_restart(name)      -> true | false, error
--   env.service_stop(name)         -> true | false, error
--   env.state_get(key, default), env.state_set(key, value), env.state_delete(key)
--   env.now()                      -> seconds since the epoch
--   env.version()                  -> the running nfSensei's release, or nil if it cannot be read
--   env.core_ssdp_on()             -> true if the core mDNS Repeater's Reflect SSDP is on

local M = {}

M.PACKAGE = "netflector"
M.SERVICE = "netflector"
M.BINARY = "/usr/local/bin/netflector"
M.BUNDLE_ROOTS = {
    "/var/nfsensei/packages/netflector",
    "/var/nfsensei/nfpack/netflector",
}
M.DATA_DIR = "/var/lib/nfsensei/netflector"
M.CONF_PATH = M.DATA_DIR .. "/config.toml"
M.LOG_PATH = "/var/log/nfsensei/netflector.log"
M.NFT_TABLE = "nfsensei"
M.SET_IFACES = "pkg_netflector_ifaces"
M.SET_SPEAKERS = "pkg_netflector_speakers"
M.SET_EVENTS = "pkg_netflector_event_ports"
M.PROGRAM_VERSION = "0.18.1"
M.MIN_NFSENSEI = "0.51.260"
M.LEASE_PATHS = {
    "/var/lib/kea/kea-leases4.csv", "/var/lib/kea/kea-leases4.csv.2",
    "/var/lib/misc/dnsmasq.leases", "/var/lib/nfsensei/dhcp/dnsmasq.leases",
}

local function trim(text)
    return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.error_text(text)
    local body = tostring(text or ""):gsub("\r", "")
    for raw in (body .. "\n"):gmatch("([^\n]*)\n") do
        local line = trim(raw)
        if line ~= "" then
            return line:sub(1, 240)
        end
    end
    return "no reason given"
end

local function new_result()
    return { ok = true, message = "" }
end

local function failed(result, message)
    result.ok = false
    result.message = message
    return result
end

-- ---------------------------------------------------------------------------
-- the program
-- ---------------------------------------------------------------------------

function M.arch(env)
    local result = env.exec("uname", { "-m" })
    if not result.ok then
        return nil
    end
    local machine = trim(result.stdout)
    if machine == "x86_64" then
        return "x86_64"
    elseif machine == "aarch64" or machine == "arm64" then
        return "aarch64"
    end
    return nil
end

function M.bundled_path(env, arch)
    for _, root in ipairs(M.BUNDLE_ROOTS) do
        local path = root .. "/bin/" .. arch .. "/netflector"
        local exists = env.exec("test", { "-f", path })
        if exists.ok then
            return path
        end
    end
    return nil
end

function M.installed(env)
    local result = env.exec("test", { "-x", M.BINARY })
    return result.ok
end

local function sha_of(env, path)
    local result = env.exec("sha256sum", { path })
    if not result.ok then
        return nil
    end
    return trim(result.stdout):match("^(%x+)")
end

function M.copy_program(env)
    local arch = M.arch(env)
    if arch == nil then
        return false, "the package has no program for this box's architecture"
    end
    local source = M.bundled_path(env, arch)
    if source == nil then
        return false, "the bundled program is missing (bin/" .. arch .. "/netflector)"
    end
    local want = sha_of(env, source)
    if want == nil then
        return false, "the bundled program cannot be read (" .. source .. ")"
    end
    if M.installed(env) and sha_of(env, M.BINARY) == want then
        return true, false
    end
    -- -f replaces the file even while the old program runs from it
    local copy = env.exec("cp", { "-f", source, M.BINARY })
    if not copy.ok then
        return false, "cannot copy the program to " .. M.BINARY .. ": " .. M.error_text(copy.error)
    end
    env.exec("chmod", { "755", M.BINARY })
    if not M.installed(env) then
        return false, M.BINARY .. " is not executable following the copy"
    end
    if sha_of(env, M.BINARY) ~= want then
        return false, M.BINARY .. " does not match the bundled program following the copy"
    end
    return true, true
end

--- Renders the program's TOML from the package settings: one directed reflector entry per interface pair, from
--- the earlier-listed interface (the client side) to the later one (the device side), SSDP only. Searches are
--- relayed client side -> device side; the devices' replies and advertisements are relayed back, which is all a
--- one-way pair of segments needs. `ssdp_keep_source` makes those replies keep the device's own address and port
--- (for apps that connect to the address a datagram came from instead of reading LOCATION); `bidirectional`
--- additionally relays searches from the device side to the client side.
local function key_part(name)
    return (tostring(name):gsub("[^%w_]", "_"))
end

function M.render_conf(cfg)
    cfg = cfg or {}
    local lines = {}
    lines[#lines + 1] = 'user = "' .. tostring(cfg.run_as or "netflector") .. '"'
    lines[#lines + 1] = 'log_level = "' .. tostring(cfg.log_level or "info") .. '"'
    local ifaces = cfg.interfaces or {}
    for i = 1, #ifaces do
        for j = i + 1, #ifaces do
            local src, dst = ifaces[i], ifaces[j]
            lines[#lines + 1] = ""
            lines[#lines + 1] = "[reflectors." .. key_part(src) .. "_to_" .. key_part(dst) .. "]"
            lines[#lines + 1] = 'source_if = "' .. tostring(src) .. '"'
            lines[#lines + 1] = 'target_if = "' .. tostring(dst) .. '"'
            lines[#lines + 1] = "ssdp = true"
            if cfg.ssdp_keep_source == true then
                lines[#lines + 1] = "ssdp_keep_source = true"
            end
            if cfg.bidirectional == true then
                lines[#lines + 1] = "bidirectional = true"
            end
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

--- The configured device MACs. device_macs is the current key; speaker_macs is read as a legacy fallback so
--- configurations written by older releases keep working unchanged.
local function device_macs(cfg)
    local primary = cfg.device_macs
    if type(primary) == "table" and #primary > 0 then
        return primary
    end
    -- an empty or absent device_macs falls back to the legacy key, so configurations
    -- written by older releases (or seeded with empty new defaults) keep working
    local legacy = cfg.speaker_macs
    if type(legacy) == "table" and #legacy > 0 then
        return legacy
    end
    return primary or legacy or {}
end

--- Resolves the configured device MACs to current IPv4 addresses. Sources in order: the neighbor table
--- (ip neigh), the DHCP lease file (kea CSV or dnsmasq format; failures are ignored), then the last known
--- address per MAC kept in state. Returns { ips, missing } and records last-known addresses in state.
function M.resolve_speakers(env, cfg)
    local wanted = {}
    for _, mac in ipairs(device_macs(cfg)) do
        wanted[tostring(mac):lower()] = tostring(mac)
    end
    local last = env.state_get("device_ips", nil) or env.state_get("speaker_ips", {}) or {}
    local found = {}

    local neigh = env.exec("ip", { "neigh" })
    if neigh.ok then
        for line in tostring(neigh.stdout or ""):gmatch("[^\n]+") do
            local ip, mac = line:match("^(%d+%.%d+%.%d+%.%d+)%s+dev%s+%S+%s+lladdr%s+(%S+)")
            if ip and mac then
                local key = mac:lower()
                if wanted[key] then
                    found[key] = ip
                    last[key] = ip
                end
            end
        end
    end

    for _, path in ipairs(M.LEASE_PATHS) do
        local leases = env.read_text(path)
        if leases then
            for line in leases:gmatch("[^\n]+") do
                -- kea CSV: ip,mac,... ; dnsmasq: expiry mac ip hostname clientid
                local ip, mac = line:match("^(%d+%.%d+%.%d+%.%d+),([0-9A-Fa-f:]+),")
                if not ip then
                    mac, ip = line:match("^%d+%s+([0-9A-Fa-f:]+)%s+(%d+%.%d+%.%d+%.%d+)%s")
                end
                if ip and mac and wanted[mac:lower()] and not found[mac:lower()] then
                    found[mac:lower()] = ip
                    last[mac:lower()] = ip
                end
            end
            break
        end
    end

    local ips, missing = {}, {}
    for key, mac in pairs(wanted) do
        local ip = found[key] or last[key]
        if ip then
            ips[#ips + 1] = ip
        else
            missing[#missing + 1] = mac
        end
    end
    table.sort(ips)
    env.state_set("device_ips", last)
    return { ips = ips, missing = missing }
end

--- Makes sure the run-as account exists, creating it if missing. Returns true, or false, reason.
function M.ensure_user(env, name)
    if type(name) ~= "string" or name == "" or name == "root" then
        return false, "run_as must be a non-root account name"
    end
    local id = env.exec("id", { name })
    if id.ok then
        return true
    end
    local made = env.exec("adduser", { "-D", "-H", "-S", "-s", "/sbin/nologin", name })
    if made.ok then
        return true
    end
    return false, "cannot create the account " .. name .. ": " .. M.error_text(made.error)
end

--- Puts the program on the box, creates its account, writes a first configuration. Nothing is started: the package
--- installs switched off (defaults.yaml).
function M.install(env, cfg)
    local result = new_result()
    cfg = cfg or {}
    local copied, why = M.copy_program(env)
    if not copied then
        return failed(result, why)
    end
    local user_ok, user_why = M.ensure_user(env, cfg.run_as or "netflector")
    if not user_ok then
        return failed(result, user_why)
    end
    local made, made_why = env.mkdir_p(M.DATA_DIR)
    if not made then
        return failed(result, "the configuration directory cannot be made: " .. M.error_text(made_why))
    end
    if env.read_text(M.CONF_PATH) == nil then
        local wrote, wrote_why = env.write_text(M.CONF_PATH, M.render_conf(cfg))
        if not wrote then
            return failed(result, "the first configuration cannot be written: " .. M.error_text(wrote_why))
        end
    end
    env.state_set("program", M.PROGRAM_VERSION)
    result.message = "The program (netflector " .. M.PROGRAM_VERSION .. ") was put in " .. M.BINARY
        .. ". Nothing is running: the package installs switched off."
    return result
end

-- ---------------------------------------------------------------------------
-- the firewall
-- ---------------------------------------------------------------------------

local function set_spec(set)
    return "inet " .. M.NFT_TABLE .. " " .. set
end

--- Puts these elements in one firewall set, in one nft transaction. Returns `true`, or `false, reason`.
function M.replace_set(env, set, elements)
    local commands = { "flush set " .. set_spec(set) }
    if #elements > 0 then
        local quoted = {}
        for _, element in ipairs(elements) do
            local s = tostring(element)
            if s:match("^%d+$") then
                quoted[#quoted + 1] = s
            else
                quoted[#quoted + 1] = '"' .. s .. '"'
            end
        end
        commands[#commands + 1] = "add element " .. set_spec(set) .. " { " .. table.concat(quoted, ", ") .. " }"
    end
    local result = env.exec("nft", { table.concat(commands, "; ") })
    if result.ok then
        return true
    end
    return false, M.error_text(result.error)
end

function M.sync_firewall(env, cfg)
    local result = new_result()
    local ifaces = cfg.interfaces or {}
    local ok, why = M.replace_set(env, M.SET_IFACES, ifaces)
    if not ok then
        return failed(result, "the interface firewall set cannot be filled: " .. tostring(why))
    end
    local resolved = M.resolve_speakers(env, cfg)
    local ok2, why2 = M.replace_set(env, M.SET_SPEAKERS, resolved.ips)
    if not ok2 then
        return failed(result, "the device firewall set cannot be filled: " .. tostring(why2))
    end
    local ports = {}
    for _, p in ipairs(cfg.event_ports or {}) do
        local n = tonumber(p)
        if n and n >= 1 and n <= 65535 and n == math.floor(n) then
            ports[#ports + 1] = tostring(n)
        end
    end
    table.sort(ports)
    local ok3, why3 = M.replace_set(env, M.SET_EVENTS, ports)
    if not ok3 then
        return failed(result, "the event port firewall set cannot be filled: " .. tostring(why3))
    end
    if #resolved.missing > 0 then
        env.state_set("last_problem", "no current address for: " .. table.concat(resolved.missing, ", "))
    else
        env.state_set("last_problem", "none")
    end
    result.message = string.format("SSDP on %d interface(s); %d device address(es) resolved%s; event ports: %s.",
        #ifaces, #resolved.ips,
        #resolved.missing > 0 and (" (" .. #resolved.missing .. " MAC(s) without a current address)") or "",
        #ports > 0 and table.concat(ports, ",") or "none")
    return result
end

-- ---------------------------------------------------------------------------
-- keeping the service in step
-- ---------------------------------------------------------------------------

function M.apply(env, cfg)
    local result = new_result()
    if type(cfg) ~= "table" then
        return failed(result, "no configuration to apply")
    end
    if cfg.enabled ~= true then
        env.service_stop(M.SERVICE)
        M.replace_set(env, M.SET_IFACES, {})
        M.replace_set(env, M.SET_SPEAKERS, {})
        env.state_set("on", false)
        result.message = "Netflector is off; its firewall sets are empty."
        return result
    end
    local conf = M.render_conf(cfg)
    local changed = env.read_text(M.CONF_PATH) ~= conf
    if changed then
        local wrote, why = env.write_text(M.CONF_PATH, conf)
        if not wrote then
            return failed(result, "the configuration cannot be written: " .. M.error_text(why))
        end
    end
    local fw = M.sync_firewall(env, cfg)
    if not fw.ok then
        return failed(result, fw.message)
    end
    if changed and env.service_running(M.SERVICE) then
        local restarted, why = env.service_restart(M.SERVICE)
        if not restarted then
            return failed(result, "the service cannot be restarted: " .. M.error_text(why))
        end
    end
    env.state_set("on", true)
    env.state_set("last_apply", env.now())
    result.message = changed and "Configuration written; the service was restarted to match. "
        or "Configuration unchanged; firewall sets in step. "
    result.message = result.message .. fw.message
    return result
end

--- daemon_start: following a boot the firewall sets are empty (the ruleset is built from the saved configuration,
--- which holds the sets but not what was in them), so they are filled again.
function M.boot(env, cfg)
    if type(cfg) ~= "table" or cfg.enabled ~= true then
        return new_result()
    end
    return M.sync_firewall(env, cfg)
end

--- Scheduled refresh: re-resolve the speaker MACs and refill the sets, so a lease change is picked up within the
--- schedule interval without waiting for the next commit.
function M.refresh(env, cfg)
    if type(cfg) ~= "table" or cfg.enabled ~= true then
        return new_result()
    end
    return M.sync_firewall(env, cfg)
end

function M.restart(env, cfg)
    local result = new_result()
    if type(cfg) ~= "table" or cfg.enabled ~= true then
        return failed(result, "netflector is off; turn it on first")
    end
    local ok, why = env.service_restart(M.SERVICE)
    if not ok then
        return failed(result, "the service cannot be restarted: " .. M.error_text(why))
    end
    result.message = "Netflector was restarted; it read its configuration and interfaces again."
    return result
end

--- Stops the service, empties the sets and takes away what the package wrote and copied. The run_as account is
--- left behind (harmless, and removing it could break another package that adopted it).
function M.uninstall(env)
    env.service_stop(M.SERVICE)
    M.replace_set(env, M.SET_IFACES, {})
    M.replace_set(env, M.SET_SPEAKERS, {})
    env.remove_dir(M.DATA_DIR)
    env.exec("rm", { "-f", M.BINARY })
    for _, key in ipairs({ "program", "last_apply", "on", "last_problem", "speaker_ips" }) do
        env.state_delete(key)
    end
    return {
        ok = true,
        message = "Netflector was stopped; its configuration, firewall sets and copy of the program were removed.",
    }
end

-- ---------------------------------------------------------------------------
-- reporting
-- ---------------------------------------------------------------------------

function M.snapshot(env, cfg)
    cfg = cfg or {}
    local ifaces = cfg.interfaces or {}
    local running = env.service_running(M.SERVICE)
    local installed = M.installed(env)
    local enabled = cfg.enabled == true
    local resolved = M.resolve_speakers(env, cfg)
    local out = {
        status = not enabled and "off" or (running and "running" or "stopped"),
        version = M.PROGRAM_VERSION,
        interfaces = #ifaces,
        reflectors = math.floor(#ifaces * (#ifaces - 1) / 2),
        devices = #resolved.ips,
        speakers = #resolved.ips,
        program = installed and ("netflector " .. M.PROGRAM_VERSION) or "not installed",
        last_problem = env.state_get("last_problem", "none"),
    }
    if not installed then
        out.detail = "The program is not on this box (" .. M.BINARY .. "): install the package again."
    elseif not enabled then
        out.detail = "Netflector is off. Turn it on in Settings."
    elseif not running then
        out.detail = "The service is not running."
    else
        out.detail = string.format("Reflecting SSDP between %d interfaces; %d device(s) resolved.", #ifaces, #resolved.ips)
    end
    return out
end

function M.health(env, cfg)
    cfg = cfg or {}
    if cfg.enabled ~= true then
        return "disabled", "Netflector is off."
    end
    if not M.installed(env) then
        return "unhealthy", "the program is not installed (" .. M.BINARY .. ")"
    end
    if not env.service_running(M.SERVICE) then
        return "unhealthy", "the netflector service is not running"
    end
    return "healthy", "netflector is running"
end

-- ---------------------------------------------------------------------------
-- validation (pure: the before_commit interceptor and the tests both call this)
-- ---------------------------------------------------------------------------

local MAC = "^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$"
local IFACE = "^[%w%_%-%.]+$"

--- Returns a list of { field, message } problems. opts: { core_ssdp = bool, was_on = bool }.
function M.validate(cfg, opts)
    opts = opts or {}
    local problems = {}
    local function problem(field, message)
        problems[#problems + 1] = { field = field, message = message }
    end
    cfg = cfg or {}
    if cfg.enabled ~= true then
        return problems
    end
    local ifaces = cfg.interfaces
    if type(ifaces) ~= "table" or #ifaces < 2 then
        problem("interfaces", "List at least two interfaces: netflector passes what it hears on each to the others.")
    else
        local seen = {}
        for _, name in ipairs(ifaces) do
            if type(name) ~= "string" or not name:match(IFACE) then
                problem("interfaces", "'" .. tostring(name) .. "' is not a valid interface name.")
            elseif seen[name] then
                problem("interfaces", "'" .. name .. "' is listed twice - each interface once (a repeat relays twice).")
            end
            seen[name] = true
        end
    end
    if opts.core_ssdp and not opts.was_on then
        problem("enabled", "Reflect SSDP is on in the core mDNS Repeater. Turn it off first: one relay per protocol (UDP 1900).")
    end
    local macs = device_macs(cfg)
    if type(macs) ~= "table" or #macs == 0 then
        problem("device_macs", "List at least one device MAC address, or no answers will be accepted.")
    else
        for _, mac in ipairs(macs) do
            if type(mac) ~= "string" or not mac:match(MAC) then
                problem("device_macs", "'" .. tostring(mac) .. "' is not a MAC address (aa:bb:cc:dd:ee:ff).")
            end
        end
    end
    local ports = cfg.event_ports
    if ports ~= nil then
        if type(ports) ~= "table" then
            problem("event_ports", "Event ports must be a list of TCP port numbers.")
        else
            for _, p in ipairs(ports) do
                local n = tonumber(p)
                if not n or n < 1 or n > 65535 or n ~= math.floor(n) then
                    problem("event_ports", "'" .. tostring(p) .. "' is not a TCP port (1-65535).")
                end
            end
        end
    end
    local run_as = cfg.run_as or "netflector"
    if run_as == "root" or run_as == "" then
        problem("run_as", "netflector refuses to drop to root; give it an account of its own.")
    end
    local level = cfg.log_level or "info"
    if level ~= "error" and level ~= "warn" and level ~= "info" and level ~= "debug" then
        problem("log_level", "Log level must be one of error, warn, info, debug.")
    end
    return problems
end

return M
