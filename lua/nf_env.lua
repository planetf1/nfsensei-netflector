-- nf_env: the real box nf_core runs on, built from the SDK modules and the sandbox's own APIs. The contract is
-- documented at the top of nf_core.lua; the tests pass a table of their own with the same functions.

local M = {}

function M.host_env()
    local nf_exec = require("nf_exec")
    local nf_state = require("nf_state")
    local env = {}

    function env.exec(cmd, args)
        return nf_exec.try(cmd, args)
    end

    function env.read_text(path)
        local ok, text = pcall(file.read, path)
        if ok and type(text) == "string" then
            return text
        end
        return nil
    end

    local function attempt(fn, ...)
        local ok, err = pcall(fn, ...)
        if ok then
            return true
        end
        return false, tostring(err)
    end

    function env.write_text(path, text)
        return attempt(file.write, path, text)
    end

    function env.mkdir_p(path)
        return attempt(file.mkdir_p, path)
    end

    function env.remove_dir(path)
        local ok, err = pcall(file.rmdir, path)
        if ok then
            return true
        end
        local text = tostring(err)
        if text:find("No such file", 1, true) or text:find("not found", 1, true) then
            return true
        end
        return false, text
    end

    -- The supervisor owns the process: status answers while the service runs, or errors while it does not.
    function env.service_running(name)
        local ok = pcall(service.status, name)
        return ok
    end

    function env.service_restart(name)
        return attempt(service.restart, name)
    end

    function env.service_stop(name)
        return attempt(service.stop, name)
    end

    function env.state_get(key, default)
        return nf_state.get(key, default)
    end

    function env.state_set(key, value)
        nf_state.set_json(key, value)
    end

    function env.state_delete(key)
        nf_state.delete(key)
    end

    function env.now()
        return os.time()
    end

    function env.version()
        local ok, text = pcall(system.version)
        if ok and type(text) == "string" then
            return text
        end
        return nil
    end

    -- The core mDNS Repeater's Reflect SSDP switch (the package declares config global_read). A configuration that
    -- cannot be read is taken as "off": the package then does what it was asked to.
    function env.core_ssdp_on()
        local ok, value = pcall(function()
            return config.get("mdns_repeater")
        end)
        return ok and type(value) == "table" and value.reflect_ssdp == true
    end

    return env
end

return M
