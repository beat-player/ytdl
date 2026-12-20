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
local downloadIndex = require("beat-ytdl.index")

local worker = {}

---@alias beat.ytdl.ErrorKind "age_restricted"|"bot_check"|"unavailable"|"private"|"http"|"unknown"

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
---@field errorKind beat.ytdl.ErrorKind?

---@class beat.ytdl.Playlist
---@field id string
---@field title string
---@field channel string?
---@field thumbnail string?
---@field items beat.ytdl.PlaylistItem[]

---@class beat.ytdl.Downloader
---@field info fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.YtInfo?, string?, beat.ytdl.ErrorKind?
---@field availability (fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.ErrorKind|"ok", string?)?
---@field download fun(self: beat.ytdl.Downloader, format: beat.ytdl.YtFormat, path: string, onProgress: fun(received: number, total: number?)?): boolean, string?, beat.ytdl.ErrorKind?
---@field search (fun(self: beat.ytdl.Downloader, query: string, opts: { kind: string, limit: number?, continuation: string? }): beat.ytdl.YtSearchResult?, string?)?
---@field playlist (fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.Playlist?, string?)?
---@field thumbnail (fun(self: beat.ytdl.Downloader, url: string, path: string): boolean?, string?)?
---@field close fun(self: beat.ytdl.Downloader)

---@class beat.ytdl.YtModule
---@field new fun(opts: { cacheDir: string?, tempDir: string? }): beat.ytdl.Downloader
---@field bestAudio fun(info: beat.ytdl.YtInfo, container: string?): beat.ytdl.YtFormat?
---@field thumbnail (fun(url: string, path: string): boolean?, string?)?

---@class beat.ytdl.FsModule
---@field mkdirAll fun(dir: string): unknown
---@field exists fun(p: string): boolean
---@field delete fun(p: string): unknown
---@field move fun(from: string, to: string): boolean?, string?
---@field read (fun(p: string): string?)? # Optional so the minimal test file systems need not keep contents
---@field write (fun(p: string, content: string): unknown)?

---@class beat.ytdl.WorkerHooks
---@field readTags (fun(file: string): string?)? # Reads a file's video id; tests fake treble
---@field writeTags (fun(file: string, changes: treble.TagChanges): boolean?, string?)? # Writes tags; tests fake treble
---@field afterDownload (fun(file: string, id: string?): unknown)? # Test seam to stop a worker abruptly

---@class beat.ytdl.WorkerEvent
---@field kind "started"|"track"|"progress"|"trackDone"|"trackSkipped"|"done"|"error"|"cancelled"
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
---@field skipped boolean?
---@field skippedCount number?
---@field tracks beat.ytdl.DownloadedTrack[]?
---@field task number?
---@field track beat.ytdl.DownloadedTrack?
---@field reason string?
---@field errorKind beat.ytdl.ErrorKind?

---@class beat.ytdl.DownloadedTrack
---@field id string
---@field path string
---@field index number
---@field title string
---@field artist string
---@field changes treble.TagChanges?
---@field skipped boolean?

---@class beat.ytdl.WorkerJob
---@field id number
---@field op string? # "download", "search", "playlist" or "thumbnails"; absent is a video download
---@field input string
---@field kind string? # "video" or "playlist" for a download
---@field playlist boolean?
---@field videoId string?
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
---@field task number?
---@field index number?
---@field count number?
---@field item beat.ytdl.PlaylistItem?
---@field ids string[]?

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

--- The video id in a file's comment tag, read by treble unless a test supplies its own reader.
---@param file string
---@param hooks beat.ytdl.WorkerHooks?
---@return string?
local function fileVideoId(file, hooks)
	if hooks ~= nil and type(hooks.readTags) == "function" then return hooks.readTags(file) end
	local loaded, audio = pcall(require, "treble.audio")
	if not loaded or type(audio) ~= "table" or type(audio.inspect) ~= "function" then return nil end
	local inspected, info = pcall(audio.inspect, file)
	if not inspected or type(info) ~= "table" then return nil end
	local tags = info.tags
	if type(tags) ~= "table" then return nil end
	return meta.videoIdFromComment(tags.comment)
end

--- Writes every tag and the embedded cover into a downloaded temp file before it gets its final
--- name. Tests supply `hooks.writeTags`; the real worker uses treble on the download state.
---@param file string
---@param changes treble.TagChanges
---@param hooks beat.ytdl.WorkerHooks?
---@return boolean ok
---@return string? err
local function writeFileTags(file, changes, hooks)
	if hooks ~= nil and type(hooks.writeTags) == "function" then
		local called, written, err = pcall(hooks.writeTags, file, changes)
		if not called then return false, tostring(written) end
		if written == false or written == nil then return false, tostring(err or "could not write the tags") end
		return true, nil
	end
	local loaded, audio = pcall(require, "treble.audio")
	if not loaded or type(audio) ~= "table" or type(audio.writeTags) ~= "function" then
		return false, "tag writing is unavailable"
	end
	local called, written, err = pcall(audio.writeTags, file, changes)
	if not called then return false, tostring(written) end
	if written == false or written == nil then return false, tostring(err or "could not write the tags") end
	return true, nil
end

---@param fs beat.ytdl.FsModule
---@param from string
---@param to string
---@return boolean ok
---@return string? err
local function moveFile(fs, from, to)
	local called, moved, err = pcall(fs.move, from, to)
	if not called then return false, tostring(moved) end
	if moved == false or moved == nil then return false, tostring(err or "could not move the download into place") end
	return true, nil
end

--- Where yt downloads raw streams before remuxing them: the plugin's private cache, because
--- Android's scoped storage refuses a `.webm` (a video type) in a shared Music folder.
---@param cacheDir string
---@return string
local function partialDir(cacheDir)
	return path.join(cacheDir, "partial")
end

--- Deletes the hidden download, remux and tag-write temp files for one target path.
---@param fs beat.ytdl.FsModule
---@param tempPath string
---@param container "webm"|"m4a"
---@param cacheDir string
local function discardTemps(fs, tempPath, container, cacheDir)
	local rawExt = container == "m4a" and ".m4a" or ".webm"
	pcall(fs.delete, tempPath)
	pcall(fs.delete, naming.partialPath(tempPath))
	pcall(fs.delete, path.join(partialDir(cacheDir), path.basename(naming.rawDownloadPath(tempPath, rawExt))))
	pcall(fs.delete, naming.tagWritePath(tempPath))
end

--- Picks the path for a video in a folder the way a fresh download names it, but returns an
--- existing file whose comment carries the same video id as already downloaded rather than
--- choosing the next numbered name. A different video with the same title still gets its own
--- `(2)` or later name.
---@param dir string
---@param stem string
---@param ext string
---@param id string
---@param fs beat.ytdl.FsModule
---@param hooks beat.ytdl.WorkerHooks?
---@return string path
---@return boolean found # True when the file is already this video's download
local function targetPath(dir, stem, ext, id, fs, hooks)
	for number = 1, 1000 do
		local candidate = path.join(dir, naming.nameAt(stem, ext, id, number))
		if not fs.exists(candidate) then return candidate, false end
		if fileVideoId(candidate, hooks) == id then return candidate, true end
		if number == 1000 then return candidate, false end
	end
	return path.join(dir, naming.nameAt(stem, ext, id, 1000)), false
end

---@param job beat.ytdl.WorkerJob
---@param send fun(event: beat.ytdl.WorkerEvent): unknown
---@param cancelled fun(): boolean
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader
---@param fs beat.ytdl.FsModule
---@param hooks beat.ytdl.WorkerHooks?
local function performVideo(job, send, cancelled, yt, downloader, fs, hooks)
	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end

	local info, infoErr, infoKind = downloader:info(job.input)
	if info == nil then
		if infoKind == "age_restricted" then
			send({
				kind = "error",
				id = job.id,
				message = "This video is age-restricted and cannot be downloaded without signing in",
				errorKind = infoKind
			})
		else
			send({ kind = "error", id = job.id, message = infoErr or "could not read the video's info", errorKind = infoKind })
		end
		return
	end
	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end

	local videoTitle = info.title or ""
	local artist, title = meta.artistTitle(info)
	local container = naming.container(job.container)
	local ext = naming.extension(container)
	-- The index is read here and written only by the service, which owns it while several
	-- downloads run at once.
	local index = downloadIndex.open(job.cacheDir, fs)
	---@param existingPath string
	local function skip(existingPath)
		-- The file is already complete; a skipped track never gets its tags rewritten.
		send({
			kind = "done",
			id = job.id,
			title = title,
			artist = artist,
			author = info.author,
			channel = info.channel,
			videoTitle = videoTitle,
			videoId = info.id,
			path = existingPath,
			container = container,
			skippedCount = 1
		})
	end

	local indexed = downloadIndex.find(index, info.id)
	if indexed ~= nil then
		skip(indexed)
		return
	end
	local outPath, alreadyThere = targetPath(job.dir, naming.fileName(artist, title, info.id), ext, info.id, fs, hooks)
	if alreadyThere then
		skip(outPath)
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
	fs.mkdirAll(job.dir)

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

	local tempPath = naming.partialPath(outPath, info.id)
	local CANCELLED = {}
	---@param received number
	---@param total number?
	local function onProgress(received, total)
		if cancelled() then error(CANCELLED, 0) end
		send({ kind = "progress", id = job.id, received = received, total = total })
	end

	local ok, downloadOk, downloadErr, downloadKind = pcall(downloader.download, downloader, format, tempPath, onProgress)
	if not ok then
		collectgarbage("collect")
		discardTemps(fs, tempPath, container, job.cacheDir)
		if downloadOk == CANCELLED then
			send({ kind = "cancelled", id = job.id })
		else
			send({ kind = "error", id = job.id, message = tostring(downloadOk) })
		end
		return
	end
	if not downloadOk then
		discardTemps(fs, tempPath, container, job.cacheDir)
		if downloadKind == "age_restricted" then
			send({
				kind = "error",
				id = job.id,
				message = "This video is age-restricted and cannot be downloaded without signing in",
				errorKind = downloadKind
			})
		else
			send({ kind = "error", id = job.id, message = downloadErr or "the download failed", errorKind = downloadKind })
		end
		return
	end
	if hooks ~= nil and type(hooks.afterDownload) == "function" then hooks.afterDownload(tempPath, info.id) end

	if cancelled() then
		collectgarbage("collect")
		discardTemps(fs, tempPath, container, job.cacheDir)
		send({ kind = "cancelled", id = job.id })
		return
	end

	local tagged, tagErr = writeFileTags(tempPath, changes, hooks)
	if not tagged then
		discardTemps(fs, tempPath, container, job.cacheDir)
		send({ kind = "error", id = job.id, message = tagErr or "could not write the tags" })
		return
	end
	if fs.exists(outPath) then
		local nextPath = targetPath(job.dir, naming.fileName(artist, title, info.id), ext, info.id, fs, hooks)
		outPath = nextPath
	end
	local moved, moveErr = moveFile(fs, tempPath, outPath)
	if not moved then
		discardTemps(fs, tempPath, container, job.cacheDir)
		send({ kind = "error", id = job.id, message = moveErr or "could not finish the download" })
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

--- Resolves an album once for all its tracks: the playlist, its folder, its track count and the
--- container. Runs as a pool job of its own so the per-track downloads that follow do not each
--- talk to YouTube about the playlist they belong to.
---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@param fs beat.ytdl.FsModule
---@return table? prepared
---@return string? err
function worker.performAlbumPrepare(job, yt, fs)
	---@type beat.ytdl.Playlist|beat.ytdl.PlaylistInfo?
	local playlist = job.playlistInfo
	local items = job.items
	local downloader = nil
	local function closeDownloader()
		if downloader ~= nil then
			pcall(downloader.close, downloader)
			downloader = nil
		end
	end
	local function fetchPlaylist(input)
		if downloader == nil then
			downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(assert(job.cacheDir)) })
		end
		local fetch = downloader.playlist
		if fetch == nil then return nil, "this version of yt does not support playlists" end
		local called, fetched, fetchErr = pcall(fetch, downloader, input)
		if not called then return nil, tostring(fetched) end
		if fetched == nil then return nil, fetchErr or "could not read the playlist" end
		return fetched, nil
	end
	if playlist == nil then
		local input = job.input
		if input == nil or input == "" then return nil, "no playlist to read" end
		local fetched, fetchErr = fetchPlaylist(input)
		if fetched == nil then
			closeDownloader()
			return nil, fetchErr
		end
		playlist = fetched
	end
	if items == nil then
		if type(playlist.items) == "table" then
			items = playlist.items
		else
			local input = job.input
			if input == nil or input == "" then input = tostring(playlist.id or "") end
			local fetched, fetchErr = fetchPlaylist(input)
			if fetched == nil then
				closeDownloader()
				return nil, fetchErr
			end
			playlist = fetched
			items = fetched.items or {}
		end
	end
	closeDownloader()
	if items == nil then items = {} end
	if #items == 0 then return nil, "The playlist has no videos to download" end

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
	return {
		dir = playlistDir,
		title = playlistTitle,
		channel = playlist.channel,
		container = container,
		ext = ext,
		trackCount = trackCount,
		items = items,
		playlistInfo = {
			id = playlist.id or "",
			title = playlist.title or "",
			channel = playlist.channel,
			thumbnail = playlist.thumbnail
		}
	}, nil
end

--- Downloads one playlist track into the album folder prepared once for the album. Its tags,
--- file name and cover follow the same rules as the single-worker playlist path, but the index is
--- updated by the service so parallel tracks never overwrite each other's entries.
---@param job beat.ytdl.WorkerJob
---@param send fun(event: beat.ytdl.WorkerEvent): unknown
---@param cancelled fun(): boolean
---@param yt beat.ytdl.YtModule
---@param downloader beat.ytdl.Downloader
---@param fs beat.ytdl.FsModule
---@param hooks beat.ytdl.WorkerHooks?
local function performTrack(job, send, cancelled, yt, downloader, fs, hooks)
	local item = job.item
	if item == nil then
		send({ kind = "error", id = job.id, task = job.task, message = "the track item is missing" })
		return
	end
	local trackNumber = type(job.index) == "number" and job.index or item.index
	if type(trackNumber) ~= "number" then trackNumber = 1 end
	local trackCount = job.count
	---@param message string
	---@param errorKind beat.ytdl.ErrorKind?
	local function fail(message, errorKind)
		send({ kind = "error", id = job.id, task = job.task, index = trackNumber, message = message, errorKind = errorKind })
	end
	-- An age-restricted video cannot be fetched without signing in, so it is skipped rather than
	-- failed: it is not retried and says nothing about YouTube limiting this client.
	---@param message string?
	local function skipRestricted(message)
		send({
			kind = "trackSkipped",
			id = job.id,
			task = job.task,
			index = trackNumber,
			reason = message,
			errorKind = "age_restricted"
		})
	end
	if cancelled() then
		send({ kind = "cancelled", id = job.id, task = job.task, index = trackNumber })
		return
	end
	local info, infoErr, infoKind = downloader:info(item.id)
	if info == nil then
		if infoKind == "age_restricted" then
			skipRestricted(infoErr)
		else
			fail(infoErr or "could not read the track", infoKind)
		end
		return
	end
	if cancelled() then
		send({ kind = "cancelled", id = job.id, task = job.task, index = trackNumber })
		return
	end
	local artist, title = meta.artistTitle(info)
	if title == "" then title = meta.trim(info.title or "") end
	local container = naming.container(job.container)
	local ext = naming.extension(container)
	local stem = naming.trackFileName(trackNumber, title, info.id)
	local outPath, alreadyThere = targetPath(job.dir, stem, ext, info.id, fs, hooks)
	if alreadyThere then
		send({
			kind = "track",
			id = job.id,
			task = job.task,
			index = trackNumber,
			count = trackCount,
			title = title,
			artist = artist,
			skipped = true
		})
		send({
			kind = "trackDone",
			id = job.id,
			task = job.task,
			index = trackNumber,
			count = trackCount,
			container = container,
			track = {
				id = info.id,
				path = outPath,
				index = trackNumber,
				title = title,
				artist = artist,
				skipped = true
			}
		})
		return
	end
	local format = yt.bestAudio(info, job.container)
	if format == nil then
		fail("no " .. tostring(job.container) .. " audio stream is available")
		return
	end
	if cancelled() then
		send({ kind = "cancelled", id = job.id, task = job.task, index = trackNumber })
		return
	end
	fs.mkdirAll(job.dir)

	local changes = meta.changes(info, {
		subfolder = job.subfolder,
		playlist = job.playlistInfo,
		index = trackNumber,
		trackCount = trackCount
	})
	if job.coverWrite then
		local coverPath = cacheCover(job, yt, downloader, fs, info.id, info.thumbnail or meta.videoThumbnail(info.id))
		if coverPath ~= nil then changes.cover = coverPath end
	end
	send({
		kind = "track",
		id = job.id,
		task = job.task,
		index = trackNumber,
		count = trackCount,
		title = title,
		artist = artist
	})

	local tempPath = naming.partialPath(outPath, info.id)
	local CANCELLED = {}
	---@param received number
	---@param total number?
	local function onProgress(received, total)
		if cancelled() then error(CANCELLED, 0) end
		send({
			kind = "progress",
			id = job.id,
			task = job.task,
			index = trackNumber,
			received = received,
			total = total
		})
	end

	local ok, downloadOk, downloadErr, downloadKind = pcall(downloader.download, downloader, format, tempPath, onProgress)
	if not ok then
		collectgarbage("collect")
		discardTemps(fs, tempPath, container, assert(job.cacheDir))
		if downloadOk == CANCELLED then
			send({ kind = "cancelled", id = job.id, task = job.task, index = trackNumber })
		else
			fail(tostring(downloadOk))
		end
		return
	end
	if not downloadOk then
		discardTemps(fs, tempPath, container, assert(job.cacheDir))
		if downloadKind == "age_restricted" then
			skipRestricted(downloadErr)
		else
			fail(downloadErr or "the download failed", downloadKind)
		end
		return
	end
	if hooks ~= nil and type(hooks.afterDownload) == "function" then hooks.afterDownload(tempPath, info.id) end
	if cancelled() then
		collectgarbage("collect")
		discardTemps(fs, tempPath, container, assert(job.cacheDir))
		send({ kind = "cancelled", id = job.id, task = job.task, index = trackNumber })
		return
	end

	local tagged, tagErr = writeFileTags(tempPath, changes, hooks)
	if not tagged then
		discardTemps(fs, tempPath, container, assert(job.cacheDir))
		fail(tagErr or "could not write the tags")
		return
	end
	if fs.exists(outPath) then
		local nextPath, nowExisting = targetPath(job.dir, stem, ext, info.id, fs, hooks)
		if nowExisting then
			discardTemps(fs, tempPath, container, assert(job.cacheDir))
			send({
				kind = "trackDone",
				id = job.id,
				task = job.task,
				index = trackNumber,
				count = trackCount,
				container = container,
				track = {
					id = info.id,
					path = nextPath,
					index = trackNumber,
					title = title,
					artist = artist,
					skipped = true
				}
			})
			return
		end
		outPath = nextPath
	end
	local moved, moveErr = moveFile(fs, tempPath, outPath)
	if not moved then
		discardTemps(fs, tempPath, container, assert(job.cacheDir))
		fail(moveErr or "could not finish the download")
		return
	end
	send({
		kind = "trackDone",
		id = job.id,
		task = job.task,
		index = trackNumber,
		count = trackCount,
		container = container,
		track = {
			id = info.id,
			path = outPath,
			index = trackNumber,
			title = title,
			artist = artist,
			changes = changes
		}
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
---@param hooks beat.ytdl.WorkerHooks?
function worker.perform(job, send, cancelled, yt, fs, hooks)
	if cancelled() then
		send({ kind = "cancelled", id = job.id })
		return
	end
	local downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(job.cacheDir) })
	if job.op == "track" then
		performTrack(job, send, cancelled, yt, downloader, fs, hooks)
	else
		performVideo(job, send, cancelled, yt, downloader, fs, hooks)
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
---@param cancelled fun(): boolean?
---@return beat.ytdl.YtSearchResult?
---@return string?
function worker.performSearch(job, yt, cancelled)
	cancelled = cancelled or function() return false end
	if cancelled() then return nil, "cancelled" end
	local downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(job.cacheDir) })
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
	if cancelled() then
		pcall(downloader.close, downloader)
		return nil, "cancelled"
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
				if cancelled() then
					pcall(downloader.close, downloader)
					return nil, "cancelled"
				end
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
	local downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(job.cacheDir) })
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

--- Probes a short list of playlist items for playability, one at a time, so the preview can mark
--- age-restricted, private and unavailable rows without trying to download them.
---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@return { results: { id: string, kind: string }[] }? result
---@return string? err
function worker.performAvailabilityProbe(job, yt)
	local ids = job.ids or {}
	if #ids == 0 then return { results = {} }, nil end
	local downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(assert(job.cacheDir)) })
	if type(downloader.availability) ~= "function" then
		pcall(downloader.close, downloader)
		return nil, "this version of yt does not check playability"
	end
	local results = {}
	for _, id in ipairs(ids) do
		local kind = downloader:availability(id)
		results[#results + 1] = { id = id, kind = kind or "unknown" }
	end
	pcall(downloader.close, downloader)
	return { results = results }, nil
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
					downloader = yt.new({ cacheDir = job.cacheDir, tempDir = partialDir(job.cacheDir) })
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
				availability = function(_, input)
					return downloader:availability(input)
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
---@return fun(): boolean cancelled
---@return threading.Channel? cancel
local function cancellation(job)
	if type(job.cancelAddress) ~= "string" then
		return function() return false end, nil
	end
	local threading = require("threading")
	local cancel = threading.channelFromAddress(job.cancelAddress)
	local requested = false
	return function()
		if requested then return true end
		if cancel:pop() ~= nil then requested = true end
		return requested
	end, cancel
end

---@param job beat.ytdl.WorkerJob
function worker.run(job)
	local op = job.op or "download"
	if op == "download" or op == "track" then
		worker.work(job)
		return
	end
	local yt = ytModule()
	if op == "search" then
		local cancelled, cancel = cancellation(job)
		local result, err = worker.performSearch(job, yt, cancelled)
		if cancel ~= nil then cancel:close() end
		return result, err
	end
	if op == "playlist" then return worker.performPlaylistFetch(job, yt) end
	if op == "prepare" then
		local fs = require("fs")
		return worker.performAlbumPrepare(job, yt, fs)
	end
	if op == "availability" then return worker.performAvailabilityProbe(job, yt) end
	if op == "thumbnails" then
		local fs = require("fs")
		return worker.performThumbnails(job, yt, fs)
	end
	return nil, "unknown worker operation: " .. tostring(op)
end

return worker
