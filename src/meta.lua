-- Turning what yt reports about a video or a playlist item into the tags a file is written with,
-- the video URL a comment names and the square a cover is cropped to. No disk, no network and no
-- beat, so the download worker and the tests read the same rules.
local naming = require("beat-ytdl.naming")

local meta = {}

---@class beat.ytdl.MusicInfo
---@field title string
---@field artist string
---@field album string?
---@field year number?

---@class beat.ytdl.PlaylistInfo
---@field id string?
---@field title string?
---@field channel string?
---@field thumbnail string?
---@field items beat.ytdl.PlaylistItem[]?

---@class beat.ytdl.Info
---@field id string
---@field title string?
---@field author string?
---@field channel string?
---@field duration number?
---@field client string?
---@field formats beat.ytdl.YtFormat[]?
---@field description string?
---@field uploadDate string?
---@field thumbnail string?
---@field music beat.ytdl.MusicInfo?

---@class beat.ytdl.TagOptions
---@field subfolder string? # The raw subfolder setting, for the album fallback
---@field playlist beat.ytdl.PlaylistInfo?
---@field index number? # The track's place in the playlist, for a playlist download
---@field trackCount number? # How many tracks the playlist has
---@field cover string? # The image file to embed as the front cover

---@param value unknown
---@return string
local function trimmed(value)
	if type(value) ~= "string" then return "" end
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param value unknown
---@return string?
local function nonempty(value)
	local text = trimmed(value)
	return text ~= "" and text or nil
end

meta.trim = trimmed

--- A channel's name for a music track: YouTube's auto-generated topic channels end in " - Topic",
--- which is not part of the artist an album search or a MusicBrainz query should name.
---@param channel string?
---@return string
local function channelName(channel)
	local name = trimmed(channel)
	return trimmed(name:gsub("%s+%-%s+[Tt][Oo][Pp][Ii][Cc]$", ""))
end
meta.channelName = channelName

---@param info { channel: string?, author: string?, title: string?, music: beat.ytdl.MusicInfo? }
---@return string
local function channelOf(info)
	return trimmed(info.channel) ~= "" and trimmed(info.channel) or trimmed(info.author)
end

--- The primary artist of a YouTube Music credit: OMusic lists collaborators after a middle dot
--- ("Doja Cat · Smino"), and the album artist has to stay the release's primary artist across
--- every track so the library keeps them in one album.
---@param name string
---@return string
local function primaryArtist(name)
	local cut = name:find(" · ", 1, true)
	if cut ~= nil then return trimmed(name:sub(1, cut - 1)) end
	return name
end

-- The uploader's promotional suffixes on a plain video title. They are not the song's title, and
-- an album's tracks only match MusicBrainz when the decorations are gone.
local TITLE_DECORATIONS = {
	["official video"] = true,
	["official audio"] = true,
	["official music video"] = true,
	["official lyric video"] = true,
	["official lyrics"] = true,
	["lyric video"] = true,
	["lyrics"] = true,
	["lyric"] = true,
	["visualizer"] = true,
	["visualiser"] = true,
	["official visualizer"] = true,
	["official visualiser"] = true,
	["music video"] = true,
	["audio"] = true,
	["video"] = true,
	["audio only"] = true,
	["m v"] = true,
	["mv"] = true,
	["hd"] = true,
	["hq"] = true,
	["4k"] = true
}

---@param title string
---@return string
local function cleanTitle(title)
	local changed = false
	local out = title:gsub("%s*[%(%[]([^%(%[%)%]]+)[%)%]]", function(inside)
		local key = trimmed(inside:lower():gsub("[%p%c]+", " "):gsub("%s+", " "))
		if TITLE_DECORATIONS[key] or key:find("^official ", 1, true) == 1 then
			changed = true
			return ""
		end
		return nil
	end)
	if not changed then return title end
	out = out:gsub("%s+[Ff][Tt]%.?%s+.*$", "")
	out = out:gsub("%s+[Ff][Ee][Aa][Tt]%.?%s+.*$", "")
	out = out:gsub("%s+[Ff][Ee][Aa][Tt][Uu][Rr][Ii][Nn][Gg]%s+.*$", "")
	out = trimmed(out)
	if out == "" then return title end
	return out
end
meta.cleanTitle = cleanTitle

--- The artist and track title: YouTube's music metadata when it marks the video as a track, else
--- the `Artist - Title` split, else the channel and the whole title. Plain video titles lose the
--- uploader's `(Official Video)`/`(Official Audio)` decorations and their trailing featured credit.
---@param info beat.ytdl.Info
---@return string artist
---@return string title
function meta.artistTitle(info)
	local channel = channelOf(info)
	local cleanChannel = channelName(channel)
	local music = info.music
	local musicArtist = type(music) == "table" and nonempty(music.artist) or nil
	local musicTitle = type(music) == "table" and nonempty(music.title) or nil

	if musicTitle ~= nil then
		local artist = musicArtist
		if artist == nil then
			local splitArtist = naming.split(info.title, cleanChannel)
			artist = splitArtist
		end
		if artist == "" then artist = cleanChannel end
		return artist, musicTitle
	end
	if musicArtist ~= nil then
		local _, splitTitle = naming.split(info.title, cleanChannel)
		local title = splitTitle ~= "" and splitTitle or trimmed(info.title)
		return musicArtist, cleanTitle(title)
	end

	local artist, title = naming.split(info.title, cleanChannel)
	if artist == "" then artist = cleanChannel end
	if title == "" then title = trimmed(info.title) end
	return artist, cleanTitle(title)
end

---@param description string?
---@return string
local function firstLine(description)
	if type(description) ~= "string" then return "" end
	for line in description:gmatch("[^\r\n]+") do
		local clean = trimmed(line)
		if clean ~= "" then return clean end
	end
	return ""
end
meta.firstLine = firstLine

---@param id string?
---@return string?
function meta.videoUrl(id)
	local text = trimmed(id)
	if text == "" then return nil end
	return "https://www.youtube.com/watch?v=" .. text
end

--- The video id a YouTube URL names, from `watch?v=`, `youtu.be/`, `shorts/` or `embed/`.
---@param text string?
---@return string?
local function videoIdInUrl(text)
	if type(text) ~= "string" then return nil end
	local url = text:match("[Hh][Tt][Tt][Pp][Ss]?://[^%s]+")
	if url == nil then return nil end
	local id = url:match("[?&]v=([%w_%-]+)")
	if id ~= nil then return id end
	id = url:match("youtu%.be/([%w_%-]+)")
	if id ~= nil then return id end
	id = url:match("youtube%.com/shorts/([%w_%-]+)")
	if id ~= nil then return id end
	return url:match("youtube%.com/embed/([%w_%-]+)")
end
meta.videoIdInUrl = videoIdInUrl

--- The video id a comment tag carries, from the URL `meta.comment` writes on its first line.
---@param comment string?
---@return string?
function meta.videoIdFromComment(comment)
	if type(comment) ~= "string" then return nil end
	for line in comment:gmatch("[^\r\n]+") do
		local id = videoIdInUrl(line)
		if id ~= nil then return id end
	end
	return nil
end

--- The comment tag: the video's URL and the first line of its description, as yt-dlp writes.
---@param info beat.ytdl.Info
---@return string?
function meta.comment(info)
	local url = meta.videoUrl(info.id)
	local line = firstLine(info.description)
	if url == nil then return line ~= "" and line or nil end
	if line ~= "" then return url .. "\n" .. line end
	return url
end

--- The release year when YouTube marks the video as a music track, else its upload date.
---@param info beat.ytdl.Info
---@return string?
function meta.date(info)
	local music = info.music
	local year = type(music) == "table" and music.year or nil
	if type(year) == "number" and year >= 1000 and year <= 9999 then
		return tostring(math.floor(year))
	end
	if type(year) == "string" and trimmed(year) ~= "" then return trimmed(year) end
	local upload = nonempty(info.uploadDate)
	if upload ~= nil then return upload end
	return nil
end

--- The tag changes for one video: title, artist, album, album artist, date, comment and, for a
--- playlist item, its track number and count. `opts.cover` adds the cover path when the caller is
--- embedding one.
---@param info beat.ytdl.Info
---@param opts beat.ytdl.TagOptions?
---@return treble.TagChanges
function meta.changes(info, opts)
	opts = opts or {}
	local artist, title = meta.artistTitle(info)
	local channel = channelOf(info)
	local cleanChannel = channelName(channel)
	local knownArtist = channelName(artist)
	if artist == "" then artist = cleanChannel end
	if title == "" then title = nonempty(info.title) or tostring(info.id or "") end
	if knownArtist == "" then knownArtist = artist end

	local music = type(info.music) == "table" and info.music or nil
	local playlist = type(opts.playlist) == "table" and opts.playlist or nil
	local playlistTitle = playlist ~= nil and nonempty(playlist.title) or nil
	local playlistArtist = playlist ~= nil and nonempty(playlist.channel) or nil
	local musicAlbum = music ~= nil and nonempty(music.album) or nil
	local musicArtist = music ~= nil and nonempty(music.artist) or nil

	-- A track YouTube marks as music carries the release's own album and artist; that beats a
	-- playlist's display title (a fan upload's "(Full Album)" title is not the album's name).
	-- A single video is its own single: its album is the cleaned track title rather than the
	-- download folder, so beat's library does not file every single under the folder as an album.
	local album = musicAlbum or playlistTitle or title
	if album == "" then album = naming.album(opts.subfolder, cleanChannel) end
	local albumArtist
	if musicArtist ~= nil then
		albumArtist = primaryArtist(channelName(musicArtist))
	elseif playlistArtist ~= nil then
		albumArtist = channelName(playlistArtist)
	else
		albumArtist = knownArtist
	end
	if albumArtist == "" then albumArtist = knownArtist end

	---@type treble.TagChanges
	local changes = {
		album = album,
		albumArtist = albumArtist
	}
	if title ~= "" then changes.title = title end
	if artist ~= "" then changes.artist = artist end
	local date = meta.date(info)
	if date ~= nil then changes.date = date end
	local comment = meta.comment(info)
	if comment ~= nil then changes.comment = comment end
	if playlist ~= nil then
		if type(opts.index) == "number" and opts.index >= 1 then changes.track = math.floor(opts.index) end
		if type(opts.trackCount) == "number" and opts.trackCount >= 1 then
			changes.trackCount = math.floor(opts.trackCount)
		end
	end
	if type(opts.cover) == "string" and opts.cover ~= "" then changes.cover = opts.cover end
	return changes
end

--- The square a cover is centre-cropped to, or nil when it is left as it is: a square source, a
--- missing size, or the "keep as is" setting. A 16:9 thumbnail crops to its middle square.
---@param width number?
---@param height number?
---@param keepAsIs boolean?
---@return { x: number, y: number, size: number }?
function meta.cropBox(width, height, keepAsIs)
	if keepAsIs == true then return nil end
	if type(width) ~= "number" or type(height) ~= "number" then return nil end
	local w, h = math.floor(width), math.floor(height)
	if w <= 0 or h <= 0 or w == h then return nil end
	local size = math.min(w, h)
	return {
		x = math.floor((w - size) / 2),
		y = math.floor((h - size) / 2),
		size = size
	}
end

--- Whether a thumbnail of this size is cropped rather than kept as it is.
---@param width number?
---@param height number?
---@param keepAsIs boolean?
---@return boolean
function meta.shouldCrop(width, height, keepAsIs)
	return meta.cropBox(width, height, keepAsIs) ~= nil
end

--- A video's 16:9 thumbnail URL, for playlist items whose search result did not carry one.
---@param id string?
---@return string?
function meta.videoThumbnail(id)
	local text = trimmed(id)
	if text == "" then return nil end
	return "https://i.ytimg.com/vi/" .. text .. "/mqdefault.jpg"
end

return meta
