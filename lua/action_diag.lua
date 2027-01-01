-- Action "diag": read-only report of how the package's supervised services are
-- registered (binary, args, state). It starts nothing and changes nothing.
local nf_result = require("nf_result")

local list = supervisor.list()
if type(list) ~= "table" then
    return nf_result.ok(nil, "supervisor.list returned " .. type(list))
end
if #list == 0 then
    return nf_result.ok(nil, "no supervised services registered")
end
local parts = {}
for _, st in ipairs(list) do
    local args = type(st.args) == "table" and table.concat(st.args, " ") or tostring(st.args)
    parts[#parts + 1] = string.format("[%s] service=%s binary=%s args=%s state=%s running=%s wanted=%s restarts=%s",
        tostring(st.name), tostring(st.service), tostring(st.binary), args,
        tostring(st.state), tostring(st.running), tostring(st.wanted), tostring(st.restart_count))
end
return nf_result.ok(nil, table.concat(parts, " || "))
