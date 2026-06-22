--[[
Small shared helpers for the Kavita plugin.
--]]

local KavitaUtil = {}

-- Redact the Kavita API key from a URL before logging or displaying it.
-- Kavita's auth model puts the key directly in the URL path
-- (/api/opds/<key>, /api/koreader/<key>) and sometimes as ?apiKey=<key>, so
-- every URL is a password-equivalent credential. Never log a raw URL.
function KavitaUtil.redact(url)
    if type(url) ~= "string" then return tostring(url) end
    url = url:gsub("(/api/opds/)[^/?#%s]+", "%1<redacted>")
    url = url:gsub("(/api/koreader/)[^/?#%s]+", "%1<redacted>")
    url = url:gsub("([?&][Aa][Pp][Ii][Kk][Ee][Yy]=)[^&#%s]+", "%1<redacted>")
    return url
end

return KavitaUtil
