-- What happens on the download thread. The main state never calls yt: it sends a job over a
-- thread, receives progress events over a channel, and can cancel the job by writing to its cancel
-- channel. `perform` is separate from the thread entry so tests can drive it with a fake downloader
-- and a fake file system; the search, playlist and thumbnail operations run on their own short
-- threads and return plain tables.
local path = require("path")
local naming = require("beat-ytdl.naming")
local meta = require("beat-ytdl.meta")
local cover = require("beat-ytdl.cover")
local searchRules = require("beat-ytdl.search")

local worker = {}

---@class beat.ytdl.YtFormat
---@field itag number
---@field mimeType string
---@field container string
---@field codec string
---@field bitrate number
---@field size number?
---@field drc boolean
---@field url string
---@field userAgent string
---@field availableAt number

---@class beat.ytdl.YtInfo: beat.ytdl.Info
---@field client string
---@field formats beat.ytdl.YtFormat[]

---@class beat.ytdl.YtSearchItem
---@field kind "video"|"playlist"
---@field id string
---@field title string
---@field channel string?
---@field channelId string?
---@field duration number?
---@field thumbnail string?
---@field published string?
---@field videoCount number?
---@field audioTracks number? # Playlist tracks whose titles are not music videos, when read
---@field videoTracks number? # Playlist tracks titled as music videos, when read

---@class beat.ytdl.YtSearchResult
---@field items beat.ytdl.YtSearchItem[]
---@field continuation string?

---@class beat.ytdl.PlaylistItem
---@field id string
---@field title string
---@field channel string?
---@field duration number?
---@field index number

---@class beat.ytdl.Playlist
---@field id string
---@field title string
---@field channel string?
---@field thumbnail string?
---@field items beat.ytdl.PlaylistItem[]

---@class beat.ytdl.Downloader
---@field info fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.YtInfo?, string?
---@field download fun(self: beat.ytdl.Downloader, format: beat.ytdl.YtFormat, path: string, onProgress: fun(received: number, total: number?)?): boolean, string?
---@field search (fun(self: beat.ytdl.Downloader, query: string, opts: { kind: string, limit: number?, continuation: string? }): beat.ytdl.YtSearchResult?, string?)?
---@field playlist (fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.Playlist?, string?)?
---@field thumbnail (fun(self: beat.ytdl.Downloader, url: string, path: string): boolean?, string?)?
---@field close fun(self: beat.ytdl.Downloader)

---@class beat.ytdl.YtModule
---@field new fun(opts: { cacheDir: string? }): beat.ytdl.Downloader
---@field bestAudio fun(info: beat.ytdl.YtInfo, container: string?): beat.ytdl.YtFormat?
---@field thumbnail (fun(url: string, path: string): boolean?, string?)?

---@class beat.ytdl.FsModule
---@field mkdirAll fun(dir: string): unknown
---@field exists fun(p: string): boolean
---@field delete fun(p: string): unknown

---@class beat.ytdl.WorkerEvent
---@field kind "started"|"track"|"progress"|"done"|"error"|"cancelled"
---@field id number
---@field title string?
---@field artist string?
---@field author string?
---@field channel string?
---@field videoTitle string?
---@field videoId string?
---@field path string?
---@field container string?
---@field received number?
---@field total number?
---@field message string?
---@field changes treble.TagChanges?
---@field playlist boolean?
---@field dir string?
---@field index number?
---@field count number?
---@field tracks beat.ytdl.DownloadedTrack[]?

---@class beat.ytdl.DownloadedTrack
---@field id string
---@field path string
---@field index number
---@field title string
---@field artist string
---@field changes treble.TagChanges

---@class beat.ytdl.WorkerJob
---@field id number
---@field op string? # "download", "search", "playlist" or "thumbnails"; absent is a video download
---@field input string
---@field kind string? # "video" or "playlist" for a download
---@field playlist boolean?
---@field container "webm"|"m4a"
---@field dir string
---@field cacheDir string
---@field bundleFile string?
---@field subfolder string?
---@field coverWrite boolean?
---@field cropCover boolean?
---@field playlistInfo beat.ytdl.PlaylistInfo?
---@field items beat.ytdl.PlaylistItem[]?
---@field trackCount number?
---@field eventsAddress string?
---@field cancelAddress string?
---@field query string?
---@field limit number?
---@field continuation string?
---@field thumbnails { key: string, url: string, path: string }[]?

---@param url string?
---@param dest string
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader?
---@return boolean ok
local function saveThumbnail(yt, downloader, url, dest)
	if type(url) ~= "string" or url == "" then return false end
	if type(yt.thumbnail) == "function" then
		local called, result, err = pcall(yt.thumbnail, url, dest)
		if called and result ~= false and not (result == nil and err ~= nil) then return true end
	end
	if downloader ~= nil and type(downloader.thumbnail) == "function" then
		local called, result, err = pcall(downloader.thumbnail, downloader, url, dest)
		if called and result ~= false and not (result == nil and err ~= nil) then return true end
	end
	return false
end

--- Downloads a thumbnail into the cache and, unless the listener keeps thumbnails as they are,
--- crops it to its centre square. Returns the image path to embed, or nil when it could not be
--- fetched.
---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader
---@param fs beat.ytdl.FsModule
---@param id string?
---@param url string?
---@return string?
local function cacheCover(job, yt, downloader, fs, id, url)
	if type(url) ~= "string" or url == "" then return nil end
	local dir = path.join(job.cacheDir, "covers")
	local coverPath = path.join(dir, naming.cacheKey(id) .. ".jpg")
	pcall(fs.mkdirAll, dir)
	if not saveThumbnail(yt, downloader, url, coverPath) and not fs.exists(coverPath) then
		return nil
	end
	if job.cropCover ~= false then
		local squarePath = path.join(dir, naming.cacheKey(id) .. ".square.jpg")
		local ok, cropped = pcall(cover.square, coverPath, squarePath)
		if ok and cropped == true then
			pcall(fs.delete, coverPath)
			return squarePath
		end
	end
	return coverPath
end

---@param job beat.ytdl.WorkerJob
---@param send fun(event: beat.ytdl.WorkerEvent): unknown
---@param cancelled fun(): boolean
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader
---@param fs beat.ytdl.FsModule
local function performVideo(job, send, cancelled, yt, downloader, fs)
	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end

	local info, infoErr = downloader:info(job.input)
	if info == nil then
		send({ kind = "error", id = job.id, message = infoErr or "could not read the video's info" })
		return
	end

	local format = yt.bestAudio(info, job.container)
	if format == nil then
		send({
			kind = "error",
			id = job.id,
			message = "no " .. job.container .. " audio stream is available for this video"
		})
		return
	end

	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end

	local videoTitle = info.title or ""
	local artist, title = meta.artistTitle(info)
	local container = naming.container(format.container)
	local ext = naming.extension(container)
	fs.mkdirAll(job.dir)
	local fileName = naming.availableName(artist, title, info.id, ext, function(candidate)
		return fs.exists(path.join(job.dir, candidate))
	end)
	local outPath = path.join(job.dir, fileName)

	local changes = meta.changes(info, { subfolder = job.subfolder })
	if job.coverWrite then
		local coverPath = cacheCover(job, yt, downloader, fs, info.id, info.thumbnail or meta.videoThumbnail(info.id))
		if coverPath ~= nil then changes.cover = coverPath end
	end

	send({
		kind = "started",
		id = job.id,
		title = title,
		artist = artist,
		author = info.author,
		channel = info.channel,
		videoTitle = videoTitle,
		videoId = info.id,
		path = outPath,
		container = container,
		changes = changes
	})

	local CANCELLED = {}
	---@param received number
	---@param total number?
	local function onProgress(received, total)
		if cancelled() then error(CANCELLED, 0) end
		send({ kind = "progress", id = job.id, received = received, total = total })
	end

	local ok, downloadOk, downloadErr = pcall(downloader.download, downloader, format, outPath, onProgress)
	if not ok then
		collectgarbage("collect")
		fs.delete(naming.partialPath(outPath))
		if downloadOk == CANCELLED then
			send({ kind = "cancelled", id = job.id })
		else
			send({ kind = "error", id = job.id, message = tostring(downloadOk) })
		end
		return
	end
	if not downloadOk then
		fs.delete(naming.partialPath(outPath))
		send({ kind = "error", id = job.id, message = downloadErr or "the download failed" })
		return
	end

	if cancelled() then
		collectgarbage("collect")
		fs.delete(outPath)
		send({ kind = "cancelled", id = job.id })
		return
	end

	send({
		kind = "done",
		id = job.id,
		title = title,
		artist = artist,
		author = info.author,
		channel = info.channel,
		videoTitle = videoTitle,
		videoId = info.id,
		path = outPath,
		container = container,
		changes = changes
	})
end

---@param job beat.ytdl.WorkerJob
---@param send fun(event: beat.ytdl.WorkerEvent): unknown
---@param cancelled fun(): boolean
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader
---@param fs beat.ytdl.FsModule
local function performPlaylist(job, send, cancelled, yt, downloader, fs)
	---@type beat.ytdl.Playlist|beat.ytdl.PlaylistInfo?
	local playlist = job.playlistInfo
	local items = job.items
	if playlist == nil then
		local fetch = downloader.playlist
		if fetch == nil then
			send({ kind = "error", id = job.id, message = "this version of yt does not support playlists" })
			return
		end
		local called, fetched, fetchErr = pcall(fetch, downloader, job.input)
		if not called then
			send({ kind = "error", id = job.id, message = tostring(fetched) })
			return
		end
		if fetched == nil then
			send({ kind = "error", id = job.id, message = fetchErr or "could not read the playlist" })
			return
		end
		playlist = fetched
	end
	if items == nil then items = playlist.items or {} end
	if #items == 0 then
		send({ kind = "error", id = job.id, message = "The playlist has no videos to download" })
		return
	end

	local playlistTitle = meta.trim(playlist.title or "")
	if playlistTitle == "" then playlistTitle = tostring(playlist.id or "Playlist") end
	local folder = naming.playlistFolder(playlist.title, playlist.id)
	local playlistDir = path.join(job.dir, folder)
	local container = naming.container(job.container)
	local ext = naming.extension(container)
	fs.mkdirAll(playlistDir)

	local trackCount = job.trackCount
	if type(trackCount) ~= "number" then
		local playlistItems = playlist.items
		local total = playlistItems ~= nil and #playlistItems or 0
		trackCount = total > 0 and total or #items
	end

	local created = {}
	local stopped = false
	local function cleanup()
		for _, createdPath in ipairs(created) do pcall(fs.delete, createdPath) end
	end
	---@param message string
	local function fail(message)
		stopped = true
		cleanup()
		send({ kind = "error", id = job.id, message = message })
	end

	send({
		kind = "started",
		id = job.id,
		title = playlistTitle,
		artist = playlist.channel,
		author = playlist.channel,
		channel = playlist.channel,
		videoTitle = playlistTitle,
		container = container,
		playlist = true,
		dir = playlistDir
	})

	---@type beat.ytdl.DownloadedTrack[]
	local tracks = {}
	for at, item in ipairs(items) do
		local index = type(item.index) == "number" and item.index or at
		if cancelled() then
			cleanup()
			send({ kind = "cancelled", id = job.id })
			return
		end

		local info, infoErr = downloader:info(item.id)
		if info == nil then
			fail("Track " .. tostring(index) .. ": " .. (infoErr or "could not read the track"))
			return
		end
		local format = yt.bestAudio(info, job.container)
		if format == nil then
			fail("Track " .. tostring(index) .. ": no " .. job.container .. " audio stream is available")
			return
		end

		local artist, title = meta.artistTitle(info)
		if title == "" then title = meta.trim(info.title or "") end
		local fileName = naming.availableTrackName(index, title, info.id, ext, function(candidate)
			return fs.exists(path.join(playlistDir, candidate))
		end)
		local outPath = path.join(playlistDir, fileName)

		local changes = meta.changes(info, {
			subfolder = job.subfolder,
			playlist = playlist,
			index = index,
			trackCount = trackCount
		})
		if job.coverWrite then
			local coverPath = cacheCover(job, yt, downloader, fs, info.id, info.thumbnail or meta.videoThumbnail(info.id))
			if coverPath ~= nil then changes.cover = coverPath end
		end

		send({
			kind = "track",
			id = job.id,
			index = index,
			count = trackCount,
			title = title,
			artist = artist
		})

		local CANCELLED = {}
		---@param received number
		---@param total number?
		local function onProgress(received, total)
			if cancelled() then error(CANCELLED, 0) end
			send({ kind = "progress", id = job.id, received = received, total = total })
		end

		local ok, downloadOk, downloadErr = pcall(downloader.download, downloader, format, outPath, onProgress)
		if not ok then
			collectgarbage("collect")
			fs.delete(naming.partialPath(outPath))
			if downloadOk == CANCELLED then
				cleanup()
				send({ kind = "cancelled", id = job.id })
			else
				fail("Track " .. tostring(index) .. ": " .. tostring(downloadOk))
			end
			return
		end
		if not downloadOk then
			fs.delete(naming.partialPath(outPath))
			fail("Track " .. tostring(index) .. ": " .. (downloadErr or "the download failed"))
			return
		end
		if cancelled() then
			collectgarbage("collect")
			fs.delete(outPath)
			cleanup()
			send({ kind = "cancelled", id = job.id })
			return
		end

		created[#created + 1] = outPath
		tracks[#tracks + 1] = {
			id = info.id,
			path = outPath,
			index = index,
			title = title,
			artist = artist,
			changes = changes
		}
	end

	if stopped then return end
	send({
		kind = "done",
		id = job.id,
		playlist = true,
		dir = playlistDir,
		title = playlistTitle,
		artist = playlist.channel,
		author = playlist.channel,
		channel = playlist.channel,
		videoTitle = playlistTitle,
		container = container,
		tracks = tracks
	})
end

--- Downloads one job and reports each phase through `send`. `cancelled()` is polled before the
--- download and inside yt's progress callback; throwing from that callback unwinds libcurl's
--- transfer and lets the partial file be removed. Returns after sending a terminal event.
---@param job beat.ytdl.WorkerJob
---@param send fun(event: beat.ytdl.WorkerEvent): unknown
---@param cancelled fun(): boolean
---@param yt beat.ytdl.YtModule
---@param fs beat.ytdl.FsModule
function worker.perform(job, send, cancelled, yt, fs)
	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end
	local downloader = yt.new({ cacheDir = job.cacheDir })
	if job.kind == "playlist" or job.playlist == true then
		performPlaylist(job, send, cancelled, yt, downloader, fs)
	else
		performVideo(job, send, cancelled, yt, downloader, fs)
	end
	pcall(downloader.close, downloader)
end

--- The thread entry: the bundle has already been loaded in this worker's state, so requiring the
--- plugin's modules and yt resolves them (and their native libraries) here.
---@param job beat.ytdl.WorkerJob
function worker.work(job)
	local threading = require("threading")
	local yt = require("yt")
	local fs = require("fs")
	local events = threading.channelFromAddress(assert(job.eventsAddress))
	local cancel = threading.channelFromAddress(assert(job.cancelAddress))
	---@param event beat.ytdl.WorkerEvent
	local function send(event)
		events:push(event)
	end
	-- A cancel request is consumed once: the progress callback asks before every report and the
	-- checks between phases ask too, so a request that arrives mid-download always ends it.
	local requested = false
	---@return boolean
	local function cancelled()
		if requested then return true end
		if cancel:pop() ~= nil then requested = true end
		return requested
	end

	local ok, err = pcall(worker.perform, job, send, cancelled, yt, fs)
	if not ok then
		send({ kind = "error", id = job.id, message = tostring(err) })
	end
	events:close()
	cancel:close()
end

---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@return beat.ytdl.YtSearchResult?
---@return string?
function worker.performSearch(job, yt)
	local downloader = yt.new({ cacheDir = job.cacheDir })
	local search = downloader.search
	if search == nil then
		pcall(downloader.close, downloader)
		return nil, "this version of yt does not support searching"
	end
	---@type "video"|"playlist"
	local kind = job.kind == "playlist" and "playlist" or "video"
	local limit = job.limit or 20
	-- YouTube's playlist filter leaves out the auto-generated OLAK5uy album playlists, so the
	-- Playlists tab searches everything and keeps the playlist items; twice the limit leaves
	-- room for the videos mixed into the same page.
	---@type yt.SearchOptions
	local opts = {
		limit = kind == "playlist" and limit * 2 or limit,
		continuation = job.continuation
	}
	if kind ~= "playlist" then opts.kind = kind end
	local called, result, err = pcall(search, downloader, job.query or "", opts)
	if not called then
		pcall(downloader.close, downloader)
		return nil, tostring(result)
	end
	if result == nil then
		pcall(downloader.close, downloader)
		return nil, err or "The search failed"
	end
	if kind == "playlist" and type(result) == "table" then
		local out = {}
		for _, item in ipairs(type(result.items) == "table" and result.items or {}) do
			if type(item) == "table" and item.kind == "playlist" and #out < limit then
				out[#out + 1] = item
			end
		end
		-- YouTube's playlist renderer gives no track titles, so a playlist's audio or video
		-- nature is read from the list once: the ranking uses it to put an album of audio
		-- uploads ahead of a playlist of music videos. Very long lists are not albums, and
		-- reading every page of one would slow a live search down.
		local fetch = downloader.playlist
		if type(fetch) == "function" then
			for _, item in ipairs(out) do
				local count = type(item.videoCount) == "number" and item.videoCount or 0
				if count <= 50 then
					local okFetch, playlist = pcall(fetch, downloader, item.id)
					if okFetch and type(playlist) == "table" then
						local audio, video = searchRules.trackKinds(playlist.items)
						if audio + video > 0 then
							item.audioTracks = audio
							item.videoTracks = video
						end
					end
				end
			end
		end
		result.items = out
	end
	pcall(downloader.close, downloader)
	return result, nil
end

---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@return beat.ytdl.Playlist?
---@return string?
function worker.performPlaylistFetch(job, yt)
	local downloader = yt.new({ cacheDir = job.cacheDir })
	local playlist = downloader.playlist
	if playlist == nil then
		pcall(downloader.close, downloader)
		return nil, "this version of yt does not support playlists"
	end
	local called, result, err = pcall(playlist, downloader, job.input)
	pcall(downloader.close, downloader)
	if not called then return nil, tostring(result) end
	if result == nil then return nil, err or "Could not load the playlist" end
	return result, nil
end

---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@param fs beat.ytdl.FsModule
---@return { key: string, path: string, ok: boolean }[]
function worker.performThumbnails(job, yt, fs)
	local results = {}
	local downloader = nil
	local items = job.thumbnails or {}
	for _, item in ipairs(items) do
		if type(item.path) == "string" and type(item.url) == "string" then
			local ok
			if fs.exists(item.path) then
				ok = true
			else
				pcall(fs.mkdirAll, path.dirname(item.path))
				if downloader == nil and type(yt.thumbnail) ~= "function" then
					downloader = yt.new({ cacheDir = job.cacheDir })
				end
				ok = saveThumbnail(yt, downloader, item.url, item.path)
			end
			results[#results + 1] = { key = item.key, path = item.path, ok = ok == true }
		end
	end
	if downloader ~= nil then pcall(downloader.close, downloader) end
	return results
end

--- The entry point a spawned thread runs once the bundle is loaded: search, playlist and thumbnail
--- operations return their answer, and a download runs the streaming worker above.
---@return beat.ytdl.YtModule
local function ytModule()
	local yt = require("yt")
	return {
		new = function(opts)
			local downloader = yt.new(opts)
			return {
				info = function(_, input)
					return downloader:info(input)
				end,
				download = function(_, format, filePath, onProgress)
					return downloader:download(format, filePath, onProgress)
				end,
				search = function(_, query, searchOpts)
					local opts = {
						kind = searchOpts.kind,
						limit = searchOpts.limit,
						continuation = searchOpts.continuation
					}
					return downloader:search(query, opts)
				end,
				playlist = function(_, input)
					return downloader:playlist(input)
				end,
				thumbnail = function(_, url, filePath)
					return downloader:thumbnail(url, filePath)
				end,
				close = function()
					downloader:close()
				end
			}
		end,
		bestAudio = function(info, container)
			return yt.bestAudio(info, container)
		end,
		thumbnail = function(url, filePath)
			return yt.thumbnail(url, filePath)
		end
	}
end

---@param job beat.ytdl.WorkerJob
function worker.run(job)
	local op = job.op or "download"
	if op == "download" then
		worker.work(job)
		return
	end
	local yt = ytModule()
	if op == "search" then return worker.performSearch(job, yt) end
	if op == "playlist" then return worker.performPlaylistFetch(job, yt) end
	if op == "thumbnails" then
		local fs = require("fs")
		return worker.performThumbnails(job, yt, fs)
	end
	return nil, "unknown worker operation: " .. tostring(op)
end

return worker
