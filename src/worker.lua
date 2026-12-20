-- What happens on the download thread. The main state never calls yt: it sends a job over a
-- thread, receives progress events over a channel, and can cancel the job by writing to its cancel
-- channel. `perform` is separate from the thread entry so tests can drive it with a fake downloader
-- and a fake file system.
local naming = require("beat-ytdl.naming")
local path = require("path")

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

---@class beat.ytdl.YtInfo
---@field id string
---@field title string?
---@field author string?
---@field duration number?
---@field client string
---@field formats beat.ytdl.YtFormat[]

---@class beat.ytdl.Downloader
---@field info fun(self: beat.ytdl.Downloader, input: string): beat.ytdl.YtInfo?, string?
---@field download fun(self: beat.ytdl.Downloader, format: beat.ytdl.YtFormat, path: string, onProgress: fun(received: number, total: number?)?): boolean, string?
---@field close fun(self: beat.ytdl.Downloader)

---@class beat.ytdl.YtModule
---@field new fun(opts: { cacheDir: string? }): beat.ytdl.Downloader
---@field bestAudio fun(info: beat.ytdl.YtInfo, container: string?): beat.ytdl.YtFormat?

---@class beat.ytdl.FsModule
---@field mkdirAll fun(dir: string): unknown
---@field exists fun(p: string): boolean
---@field delete fun(p: string): unknown

---@class beat.ytdl.WorkerEvent
---@field kind "started"|"progress"|"done"|"error"|"cancelled"
---@field id number
---@field title string?
---@field artist string?
---@field author string?
---@field videoTitle string?
---@field videoId string?
---@field path string?
---@field container string?
---@field received number?
---@field total number?
---@field message string?

---@class beat.ytdl.WorkerJob
---@field id number
---@field input string
---@field container "webm"|"m4a"
---@field dir string
---@field cacheDir string
---@field bundleFile string
---@field eventsAddress string
---@field cancelAddress string

--- The thread entry: the bundle has already been loaded in this worker's state, so requiring the
-- plugin's modules and yt resolves them (and their native libraries) here.
---@param job beat.ytdl.WorkerJob
function worker.work(job)
	local threading = require("threading")
	local yt = require("yt")
	local fs = require("fs")
	local events = threading.channelFromAddress(job.eventsAddress)
	local cancel = threading.channelFromAddress(job.cancelAddress)
	---@param event beat.ytdl.WorkerEvent
	local function send(event)
		events:push(event)
	end
	--- A cancel request is consumed once: the progress callback asks before every report and the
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

--- Downloads one job and reports each phase through `send`. `cancelled()` is polled before the
-- download and inside yt's progress callback; throwing from that callback unwinds libcurl's
-- transfer and lets the partial file be removed. Returns after sending a terminal event.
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
	local function closeDownloader()
		pcall(downloader.close, downloader)
	end

	local info, infoErr = downloader:info(job.input)
	if info == nil then
		closeDownloader()
		send({ kind = "error", id = job.id, message = infoErr or "could not read the video's info" })
		return
	end

	local format = yt.bestAudio(info, job.container)
	if format == nil then
		closeDownloader()
		send({
			kind = "error",
			id = job.id,
			message = "no " .. job.container .. " audio stream is available for this video"
		})
		return
	end

	if cancelled() then
		closeDownloader()
		send({ kind = "cancelled", id = job.id })
		return
	end

	local videoTitle = info.title or ""
	local artist, title = naming.split(videoTitle, info.author)
	local container = naming.container(format.container)
	fs.mkdirAll(job.dir)
	local fileName = naming.availableName(artist, title, info.id, container, function(candidate)
		return fs.exists(path.join(job.dir, candidate))
	end)
	local outPath = path.join(job.dir, fileName)

	send({
		kind = "started",
		id = job.id,
		title = title,
		artist = artist,
		author = info.author,
		videoTitle = videoTitle,
		videoId = info.id,
		path = outPath,
		container = container
	})

	local CANCELLED = {}
	---@param received number
	---@param total number?
	local function onProgress(received, total)
		if cancelled() then error(CANCELLED, 0) end
		send({ kind = "progress", id = job.id, received = received, total = total })
	end

	local ok, downloadOk, downloadErr = pcall(downloader.download, downloader, format, outPath, onProgress)
	closeDownloader()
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
		videoTitle = videoTitle,
		videoId = info.id,
		path = outPath,
		container = container
	})
end

return worker
