-- Action "Apply Sonos preset": stages the settings Sonos apps need into the candidate configuration.
-- It changes nothing on the box until the operator commits, and it never touches the device MACs,
-- which are specific to each box.
local nf_result = require("nf_result")

local ok_ports, err_ports = pcall(function() config.set_own("event_ports", { 3400, 3401 }) end)
local ok_source, err_source = pcall(function() config.set_own("ssdp_keep_source", true) end)
if not ok_ports or not ok_source then
    return nf_result.fail("the Sonos preset could not be staged: " .. tostring(err_ports or err_source))
end
return nf_result.ok(nil, "Sonos preset staged: event callback ports 3400/3401 and keep-source on. " ..
    "List your players' MAC addresses under Device MAC Addresses, then commit to apply.")
