-- The pure rules for turning what YouTube reports about a video into a file name, a download
-- folder and tags: no disk, no network, no beat, so the download worker and the tests can both use
-- them without a running app.
local naming = {}

-- Long enough for a whole music title while staying under filesystems' 255-byte file name limit
-- once the extension, a possible duplicate suffix and the folder's own prefix are added.
local MAX_NAME_BYTES = 120

---@param text string
---@return string
local function trim(text)
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Collapses spaces and removes the characters no common filesystem accepts, so the same clean
--- name is safe on Linux, macOS, Windows and Android's shared storage.
---@param text string
---@return string
local function clean(text)
	local cleaned = text:gsub("[%c\\/:*?\"<>|]", " "):gsub("%s+", " ")
	cleaned = cleaned:gsub("^[%.%s]+", ""):gsub("[%.%s]+$", "")
	return cleaned
end
naming.clean = clean

--- Cuts a UTF-8 string to at most `limit` bytes without splitting a code point.
---@param text string
---@param limit number
---@return string
local function truncateUtf8(text, limit)
	if #text <= limit then return text end
	local cut = limit
	while cut > 0 do
		local byte = text:byte(cut + 1)
		if byte == nil or byte < 0x80 or byte >= 0xC0 then break end
		cut -= 1
	end
	local shortened = text:sub(1, cut):gsub("[%.%s]+$", "")
	if shortened == "" then return text:sub(1, 1) end
	return shortened
end

--- Splits a video title into the artist and the track title. YouTube music uploads are usually
--- `Artist - Title`; when a title has no such split, the channel is the artist and the whole title
--- is the track's. Both sides must have something in them so `A - ` and ` - B` stay unsplit.
---@param title string?
---@param channel string?
---@return string artist
---@return string track
function naming.split(title, channel)
	local videoTitle = trim(tostring(title or ""))
	local uploader = trim(tostring(channel or ""))
	local at = videoTitle:find(" - ", 1, true)
	if at ~= nil then
		local left = trim(videoTitle:sub(1, at - 1))
		local right = trim(videoTitle:sub(at + 3))
		if left ~= "" and right ~= "" then return left, right end
	end
	return uploader, videoTitle
end

--- The file's stem: `Artist - Title`, or just the title when there is no separate artist, falling
--- back to the video id when a title cleans away to nothing. `ext` is appended when given.
---@param artist string?
---@param title string?
---@param id string?
---@param ext string?
---@return string
function naming.fileName(artist, title, id, ext)
	local cleanArtist = clean(tostring(artist or ""))
	local cleanTitle = clean(tostring(title or ""))
	local stem
	if cleanArtist ~= "" and cleanTitle ~= "" then
		stem = cleanArtist .. " - " .. cleanTitle
	elseif cleanTitle ~= "" then
		stem = cleanTitle
	elseif cleanArtist ~= "" then
		stem = cleanArtist
	else
		stem = clean(tostring(id or ""))
	end
	if stem == "" then stem = clean(tostring(id or "")) end
	if stem == "" then stem = "audio" end
	stem = truncateUtf8(stem, MAX_NAME_BYTES)
	if ext == nil or ext == "" then return stem end
	return stem .. "." .. ext:gsub("[^%w]", "")
end

--- The name at `number` in a folder's sequence of unique names: the bare stem at 1,
--- `stem (2).ext` through `(999)`, then `stem [id].ext` after that. The fallback at 1000 is
--- already tied to the video, so it is the last candidate the sequence offers.
---@param stem string
---@param ext string
---@param id string?
---@param number number?
---@return string
function naming.nameAt(stem, ext, id, number)
	local at = type(number) == "number" and math.floor(number) or 1
	if at <= 1 then return stem .. "." .. ext end
	if at <= 999 then return stem .. " (" .. at .. ")." .. ext end
	local fallback = clean(tostring(id or ""))
	if fallback == "" then fallback = "audio" end
	return stem .. " [" .. fallback .. "]." .. ext
end

--- Picks a file name in a folder that does not overwrite an existing file: `name.ext`, then
--- `name (2).ext`, and so on. `exists` is given the candidate file name inside the folder.
---@param artist string?
---@param title string?
---@param id string?
---@param ext string
---@param exists fun(name: string): boolean
---@return string
function naming.availableName(artist, title, id, ext, exists)
	local stem = naming.fileName(artist, title, id)
	for number = 1, 1000 do
		local candidate = naming.nameAt(stem, ext, id, number)
		if not exists(candidate) or number == 1000 then return candidate end
	end
	return naming.nameAt(stem, ext, id, 1000)
end

--- The hidden temporary file a download writes before moving it into place: it keeps the final
--- extension so Android's scoped storage accepts it in a shared media folder, and the leading
--- dot keeps the scanner from reading a half-written file. An optional token sits before `.part`
--- so two parallel downloads that pick the same title never share a temporary file.
---@param path string
---@param token string?
---@return string
function naming.partialPath(path, token)
	local dir, base = path:match("^(.*[/\\])([^/\\]+)$")
	if dir == nil then dir, base = "", path end
	local stem, ext = base:match("^(.+)(%.[^%.]+)$")
	if stem == nil or stem == "" then stem, ext = base, "" end
	local middle = ""
	if type(token) == "string" then
		local cleanToken = clean(token)
		if cleanToken ~= "" then middle = "." .. cleanToken end
	end
	return dir .. "." .. stem .. middle .. ".part" .. ext
end

--- The hidden raw stream name yt writes beside a download before remuxing it, with the raw
--- container's extension (`.m4a` or `.webm`) over the path's own extension.
---@param path string
---@param rawExt string? # Includes the dot; defaults to the path's own extension
---@return string
function naming.rawDownloadPath(path, rawExt)
	local dir, base = path:match("^(.*[/\\])([^/\\]+)$")
	if dir == nil then dir, base = "", path end
	local stem, ext = base:match("^(.+)(%.[^%.]+)$")
	if stem == nil or stem == "" then stem, ext = base, "" end
	if type(rawExt) == "string" and rawExt ~= "" then ext = rawExt end
	return dir .. "." .. stem .. ".raw" .. ext
end

--- The hidden file treble builds a tag rewrite in before replacing the file at `path`, which is
--- the same shape as its own `temporaryPath`.
---@param path string
---@return string
function naming.tagWritePath(path)
	local dir, base = path:match("^(.*[/\\])([^/\\]+)$")
	if dir == nil then dir, base = "", path end
	local stem, ext = base:match("^(.+)(%.[^%.]+)$")
	if stem == nil or stem == "" then stem, ext = base, "" end
	return dir .. "." .. stem .. ".treble-write" .. ext
end

--- A format setting or message value as the container yt downloads: Opus is WebM, AAC is M4A.
---@param format unknown
---@return "webm"|"m4a"
function naming.container(format)
	if format == "m4a" or format == "aac" then return "m4a" end
	return "webm"
end

--- The extension a downloaded file is written with: Opus is remuxed into Ogg (`.opus`) and AAC
--- into M4A (`.m4a`), whatever container yt asked for.
---@param container unknown
---@return "opus"|"m4a"
function naming.extension(container)
	if naming.container(container) == "m4a" then return "m4a" end
	return "opus"
end

--- The leading two-digit number a playlist track's file name starts with.
---@param index number?
---@return string
function naming.trackPrefix(index)
	local number = type(index) == "number" and math.floor(index) or 1
	if number < 1 then number = 1 end
	return string.format("%02d", number)
end

--- A playlist track's file name stem: `NN - Title`, falling back to the video id when the title
--- cleans away to nothing. `ext` is appended when given.
---@param index number?
---@param title string?
---@param id string?
---@param ext string?
---@return string
function naming.trackFileName(index, title, id, ext)
	local prefix = naming.trackPrefix(index)
	local cleanTitle = clean(tostring(title or ""))
	local stem
	if cleanTitle ~= "" then
		stem = prefix .. " - " .. cleanTitle
	else
		local fallback = clean(tostring(id or ""))
		stem = fallback ~= "" and (prefix .. " - " .. fallback) or prefix
	end
	stem = truncateUtf8(stem, MAX_NAME_BYTES)
	if ext == nil or ext == "" then return stem end
	return stem .. "." .. ext:gsub("[^%w]", "")
end

--- Picks a playlist track file name that does not overwrite an existing file in the playlist's
--- folder: `NN - Title.ext`, then `NN - Title (2).ext`, and so on.
---@param index number?
---@param title string?
---@param id string?
---@param ext string
---@param exists fun(name: string): boolean
---@return string
function naming.availableTrackName(index, title, id, ext, exists)
	local stem = naming.trackFileName(index, title, id)
	for number = 1, 1000 do
		local candidate = naming.nameAt(stem, ext, id, number)
		if not exists(candidate) or number == 1000 then return candidate end
	end
	return naming.nameAt(stem, ext, id, 1000)
end

--- The folder a downloaded playlist is placed in under the subfolder: its cleaned title, or the
--- playlist id when the title has nothing usable left.
---@param title string?
---@param id string?
---@return string
function naming.playlistFolder(title, id)
	local name = clean(tostring(title or ""))
	if name == "" then name = clean(tostring(id or "")) end
	if name == "" then name = "Playlist" end
	name = truncateUtf8(name, MAX_NAME_BYTES)
	if name == "" then return "Playlist" end
	return name
end

--- A key that is safe as a file name inside the plugin's cache folder.
---@param text string?
---@return string
function naming.cacheKey(text)
	local key = clean(tostring(text or ""))
	if key == "" then return "item" end
	return truncateUtf8(key, 64)
end

--- The download folder's path relative to the music root. Nested subfolders are kept, with each
--- segment cleaned so a setting cannot write outside the root or name an unportable folder. An
--- empty setting means the default folder.
---@param subfolder unknown
---@return string
function naming.folder(subfolder)
	local raw = trim(tostring(subfolder or "")):gsub("\\", "/")
	local segments = {}
	for segment in raw:gmatch("[^/]+") do
		local cleaned = clean(segment)
		if cleaned ~= "" and cleaned ~= "." and cleaned ~= ".." then segments[#segments + 1] = cleaned end
	end
	if #segments == 0 then return "YouTube" end
	return table.concat(segments, "/")
end

--- The raw subfolder setting, cleaned only enough to be a usable album name: empty when unset so
--- a video without music metadata can fall back to its channel.
---@param subfolder unknown
---@return string
function naming.albumSubfolder(subfolder)
	return trim(tostring(subfolder or ""))
end

--- The album tag a download gets: the subfolder setting when one is set, otherwise the channel
--- (or the default folder when a video has no channel either).
---@param subfolder unknown
---@param channel string?
---@return string
function naming.album(subfolder, channel)
	local raw = naming.albumSubfolder(subfolder)
	if raw ~= "" then return raw end
	local uploader = trim(tostring(channel or ""))
	if uploader ~= "" then return uploader end
	return "YouTube"
end

return naming
