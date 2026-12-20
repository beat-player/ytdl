-- The pure rules for the search field: the query is tidied and run as an album search on the
-- Playlists tab, and album-like playlists are ranked ahead of other playlists. Nothing here
-- touches the network so the ranking can be tested from fixtures.
local search = {}

---@param text unknown
---@return string
local function trim(text)
	if type(text) ~= "string" then return "" end
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Collapses whitespace and strips wrapping quotes or leading/trailing punctuation a pasted
--- query carries, keeping the words searched for.
---@param query string?
---@return string
function search.cleanQuery(query)
	local text = type(query) == "string" and query or ""
	text = text:gsub("%s+", " ")
	text = trim(text)
	text = text:gsub('^["\']+', ""):gsub('["\']+$', "")
	text = text:gsub("^[%-–—,;:]+%s*", ""):gsub("[%-–—,;:]+$", "")
	return trim(text)
end

--- The Playlists tab's query: the cleaned words with `album` added unless they already say it.
---@param query string?
---@return string
function search.albumQuery(query)
	local clean = search.cleanQuery(query)
	if clean == "" then return clean end
	local lower = clean:lower()
	if lower:find("%f[%a]album%f[%A]") then return clean end
	return clean .. " album"
end

---@param text string
---@return string[]
local function words(text)
	local out = {}
	for word in text:lower():gmatch("[%w']+") do out[#out + 1] = word end
	return out
end

--- Whether a playlist track title is a music video rather than an audio upload: YouTube Music
--- album tracks are audio uploads, while playlists of official videos are marked as such.
---@param title unknown
---@return boolean
local function isMusicVideoTitle(title)
	if type(title) ~= "string" then return false end
	local lower = title:lower()
	return lower:find("official video", 1, true) ~= nil or lower:find("music video", 1, true) ~= nil
end

--- Count the audio and music-video tracks in a playlist from their titles. A playlist whose
--- tracks are all audio is the album version; one whose tracks are mostly marked videos is a
--- music-video playlist, even when YouTube gave it a YouTube Music id.
---@param items { title: string? }[]?
---@return number audio
---@return number video
function search.trackKinds(items)
	local audio, video = 0, 0
	if type(items) ~= "table" then return audio, video end
	for _, item in ipairs(items) do
		if type(item) == "table" then
			if isMusicVideoTitle(item.title) then
				video += 1
			else
				audio += 1
			end
		end
	end
	return audio, video
end

--- Whether a playlist looks like a YouTube Music album: an auto-generated album list with an
--- album-like count and a Topic channel, or its title says album.
---@param item { id: string?, title: string?, channel: string?, videoCount: number? }
---@return boolean
function search.isAlbumPlaylist(item)
	local id = tostring(item.id or "")
	local title = tostring(item.title or ""):lower()
	local channel = tostring(item.channel or ""):lower()
	if id:sub(1, 8) == "OLAK5uy_" then return true end
	if channel:sub(-8) == " - topic" and title:find("%f[%a]album%f[%A]") then return true end
	return false
end

---@param item { id: string?, title: string?, channel: string?, videoCount: number?, audioTracks: number?, videoTracks: number? }
---@param queryWords string[]
---@return number
local function playlistScore(item, queryWords)
	local id = tostring(item.id or "")
	local title = tostring(item.title or "")
	local lowerTitle = title:lower()
	local channel = tostring(item.channel or "")
	local lowerChannel = channel:lower()
	local haystack = lowerTitle .. " " .. lowerChannel
	local count = item.videoCount
	local score = 0

	local albumId = id:sub(1, 8) == "OLAK5uy_"
	local topic = lowerChannel:sub(-8) == " - topic"
	if albumId then score += 120 end
	if topic then score += 50 end
	if albumId and topic then score += 60 end
	if lowerTitle:find("%f[%a]album%f[%A]") then score += 30 end
	if lowerTitle:find("%f[%a]full album%f[%A]") then score += 25 end
	if lowerTitle:find("%f[%a]official%f[%A]") then score += 10 end
	if type(count) == "number" and count >= 4 and count <= 40 then score += 15 end
	if type(count) == "number" and count > 40 then score -= 10 end

	-- The tracks decide what a playlist is when they were read: an album of audio uploads beats
	-- a music-video playlist, and a mostly-video playlist is ranked below it even with an
	-- OLAK5uy_ id or a matching title.
	local audio, video = item.audioTracks, item.videoTracks
	if type(audio) == "number" and type(video) == "number" and audio + video > 0 then
		score += math.floor(120 * (audio - video) / (audio + video) + 0.5)
	end

	local matched, total = 0, 0
	for _, word in ipairs(queryWords) do
		if word ~= "album" then
			total += 1
			if haystack:find(word, 1, true) then matched += 1 end
		end
	end
	score += matched * 25
	if total > 0 and matched == total then score += 35 end
	return score
end

-- What the last ranking was built from, so a frame that asks again with the same list and query
-- gets the same array instead of sorting it again. Lists are cached by identity, weakly.
---@class beat.ytdl.RankCache
---@field items table[]
---@field query string
---@field ranked table[]
---@type table<table[], beat.ytdl.RankCache>
local rankCache = setmetatable({}, { __mode = "k" })

--- Playlists ranked album-like first, preserving YouTube's order for equal scores. Other kinds
--- are returned in the order yt gave them.
---@param items table[]
---@param query string?
---@param kind string?
---@return table[]
function search.rankItems(items, query, kind)
	if kind ~= "playlist" or #items < 2 then return items end
	local clean = search.cleanQuery(query)
	local known = rankCache[items]
	if known ~= nil and known.query == clean then return known.ranked end

	local queryWords = words(clean)
	---@class beat.ytdl.RankedItem
	---@field item table
	---@field score number
	---@field index number
	---@type beat.ytdl.RankedItem[]
	local scored = {}
	for at, item in ipairs(items) do
		scored[at] = { item = item, score = playlistScore(item, queryWords), index = at }
	end
	table.sort(scored, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return a.index < b.index
	end)
	---@type table[]
	local ranked = {}
	for at, entry in ipairs(scored) do ranked[at] = entry.item end
	rankCache[items] = { items = items, query = clean, ranked = ranked }
	return ranked
end

return search
