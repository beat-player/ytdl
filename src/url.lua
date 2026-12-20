-- Recognizing YouTube video links. This is the main thread's quick check before anything is queued
-- to the download worker; yt still parses the URL itself, so this only accepts the standard watch,
-- share, shorts, embed and live shapes and bare 11-character ids, never another site's `?v=`.
local url = {}

---@param text string
---@return string
local function trim(text)
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param host string
---@return string
local function normalizeHost(host)
	host = host:lower():gsub(":%d+$", "")
	for _, prefix in ipairs({ "www.", "m.", "music." }) do
		if host:sub(1, #prefix) == prefix then host = host:sub(#prefix + 1) end
	end
	return host
end

---@param id string?
---@return string?
local function eleven(id)
	if id ~= nil and id:match("^[%w_%-]+$") ~= nil and #id == 11 then return id end
	return nil
end

--- The 11-character id of a YouTube video, from a URL or a bare id, or nil when the input is not
--- one of YouTube's video links.
---@param input string
---@return string?
function url.videoId(input)
	local text = trim(input)
	if text == "" then return nil end

	if text:match("^[%w_%-]+$") ~= nil then
		if #text == 11 then return text end
		return nil
	end

	local host, rest = text:match("^https?://([^/?#]+)(.*)$")
	if host == nil then
		host, rest = text:match("^([^/?#]+)(/.*)$")
	end
	if host == nil or rest == nil then return nil end
	host = normalizeHost(host)
	if host ~= "youtube.com" and host ~= "youtu.be" and host ~= "youtube-nocookie.com" then return nil end

	if host == "youtu.be" then
		local id = rest:match("^/([%w_%-]+)")
		return eleven(id)
	end

	local path = rest:match("^([^?#]*)") or ""
	if path == "/watch" or path == "/watch/" then
		local id = rest:match("[?&]v=([%w_%-]+)")
		return eleven(id)
	end
	for _, prefix in ipairs({ "/shorts/", "/embed/", "/live/" }) do
		if path:sub(1, #prefix) == prefix then
			local id = path:sub(#prefix + 1):match("^([%w_%-]+)$")
			return eleven(id)
		end
	end
	return nil
end

--- A pasted block of text as the distinct YouTube links in it and the tokens that were not.
--- Links may be separated by new lines, spaces or commas.
---@param text string?
---@return { id: string, input: string }[] links
---@return string[] invalid
function url.parseList(text)
	local links = {}
	local invalid = {}
	local seen = {}
	for token in tostring(text or ""):gmatch("[^%s,]+") do
		local id = url.videoId(token)
		if id == nil then
			invalid[#invalid + 1] = token
		elseif not seen[id] then
			seen[id] = true
			links[#links + 1] = { id = id, input = token }
		end
	end
	return links, invalid
end

return url
