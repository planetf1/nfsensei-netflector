-- pre_install: nothing to check ahead of the install; the manifest declares min_nfsensei and the daemon enforces it.
local nf_result = require("nf_result")
return nf_result.ok()
