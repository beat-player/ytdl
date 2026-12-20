-- The download queue, the search field's service and the playlist preview. Downloads run one at a
-- time on a worker thread that loads the plugin bundle (and yt's native libraries) in its own Lua
-- state; progress and results come back over a channel, so the UI thread only polls. Search,
-- playlist lookups and thumbnails run on short worker threads of their own. After a job finishes
-- the folder is added to the library and, once the scanner has put its files there, their tags and
-- covers are written through the metadata service; a finished playlist is an album in the library
-- and can be matched on MusicBrainz when that plugin is loaded.
local path = require("path")
local fs = require("fs")
local threading = require("threading")
local beatApi = require("beat")
local paths = require("beat.paths")
local naming = require("beat-ytdl.naming")
local meta = require("beat-ytdl.meta")
local url = require("beat-ytdl.url")
local byteFormat = require("beat-ytdl.format")
local searchRules = require("beat-ytdl.search")

---@class beat.ytdl.UrlMessage: beat.MessageFields
---@field type "ytdl:url"
---@field custom true
---@field value string

---@class beat.ytdl.FormatMessage: beat.MessageFields
---@field type "ytdl:format"
---@field custom true
---@field format "webm"|"m4a"

---@class beat.ytdl.ToggleFormatMessage: beat.MessageFields
---@field type "ytdl:toggleFormat"
---@field custom true

---@class beat.ytdl.SubmitMessage: beat.MessageFields
---@field type "ytdl:submit"
---@field custom true

---@class beat.ytdl.QueryMessage: beat.MessageFields
---@field type "ytdl:query"
---@field custom true
---@field value string

---@class beat.ytdl.SearchMessage: beat.MessageFields
---@field type "ytdl:search"
---@field custom true
---@field query string
---@field kind "video"|"playlist"

---@class beat.ytdl.SearchMoreMessage: beat.MessageFields
---@field type "ytdl:searchMore"
---@field custom true

---@class beat.ytdl.KindMessage: beat.MessageFields
---@field type "ytdl:kind"
---@field custom true
---@field kind "video"|"playlist"

---@class beat.ytdl.OpenPlaylistMessage: beat.MessageFields
---@field type "ytdl:openPlaylist"
---@field custom true
---@field input string

---@class beat.ytdl.ClosePlaylistMessage: beat.MessageFields
---@field type "ytdl:closePlaylist"
---@field custom true

---@class beat.ytdl.ToggleTrackMessage: beat.MessageFields
---@field type "ytdl:toggleTrack"
---@field custom true
---@field index number

---@class beat.ytdl.SelectAllMessage: beat.MessageFields
---@field type "ytdl:selectAll"
---@field custom true
---@field value boolean

---@class beat.ytdl.DownloadPlaylistMessage: beat.MessageFields
---@field type "ytdl:downloadPlaylist"
---@field custom true
---@field format "webm"|"m4a"|nil

---@class beat.ytdl.MatchAlbumMessage: beat.MessageFields
---@field type "ytdl:matchAlbum"
---@field custom true
---@field albumId number

---@class beat.ytdl.EnqueueMessage: beat.MessageFields
---@field type "ytdl:enqueue"
---@field custom true
---@field input string
---@field format "webm"|"m4a"

---@class beat.ytdl.CancelMessage: beat.MessageFields
---@field type "ytdl:cancel"
---@field custom true
---@field id number

---@class beat.ytdl.DismissMessage: beat.MessageFields
---@field type "ytdl:dismiss"
---@field custom true
---@field id number

---@class beat.ytdl.DownloadAgainMessage: beat.MessageFields
---@field type "ytdl:downloadAgain"
---@field custom true
---@field id number

---@class beat.ytdl.ClearMessage: beat.MessageFields
---@field type "ytdl:clear"
---@field custom true

---@class beat.ytdl.SearchRequest
---@field query string
---@field kind "video"|"playlist"
---@field continuation string?
---@field append boolean
---@field token number

---@class beat.ytdl.SearchState
---@field query string
---@field kind "video"|"playlist"
---@field items beat.ytdl.YtSearchItem[]
---@field continuation string?
---@field loading boolean
---@field error string?
---@field token number
---@field handle threading.PoolHandle?
---@field cancel threading.Channel?
---@field jobToken number?
---@field queuedJob beat.ytdl.SearchRequest?
---@field pending boolean
---@field pendingAt number?
---@field requestQuery string?
---@field append boolean

---@class beat.ytdl.PreviewState
---@field input string
---@field token number
---@field started boolean
---@field loading boolean
---@field error string?
---@field playlist beat.ytdl.Playlist?
---@field selected table<number, boolean>

---@class beat.ytdl.ThumbEntry
---@field key string
---@field url string
---@field path string
---@field state "loading"|"done"|"failed"

---@class beat.ytdl.DownloadStatus
---@field id number
---@field kind "video"|"playlist"
---@field input string
---@field videoId string?
---@field playlist boolean
---@field skipped number
---@field resumed boolean?
---@field container "webm"|"m4a"
---@field status "queued"|"starting"|"downloading"|"adding"|"done"|"error"|"cancelled"|"cancelling"
---@field statusText string
---@field label string
---@field detail string?
---@field error string?
---@field title string?
---@field artist string?
---@field author string?
---@field videoTitle string?
---@field trackIndex number?
---@field trackCount number?
---@field trackTitle string?
---@field tracks beat.ytdl.DownloadedTrack[]?
---@field path string?
---@field dir string
---@field cacheDir string
---@field subfolder string
---@field coverWrite boolean
---@field cropCover boolean
---@field playlistInfo beat.ytdl.PlaylistInfo?
---@field items beat.ytdl.PlaylistItem[]?
---@field received number
---@field total number?
---@field cancelRequested boolean
---@field final boolean
---@field closed boolean
---@field trackId number?
---@field albumId number?
---@field albumTitle string?
---@field albumArtist string?
---@field cancelMessage beat.ytdl.CancelMessage
---@field dismissMessage beat.ytdl.DismissMessage
---@field downloadAgainMessage beat.ytdl.DownloadAgainMessage
---@field events threading.Channel
---@field cancel threading.Channel
---@field eventAddress string
---@field cancelAddress string
---@field handle threading.PoolHandle?

-- Jobs whose worker was still alive when the service shut down. Their channels must outlive the
-- worker's attach, so they are kept until the process ends rather than finalized by the collector.
---@type beat.ytdl.DownloadStatus[]
local abandonedJobs = {}

-- Cancel channels for searches that were still running at shutdown, kept for the same reason.
---@type threading.Channel[]
local abandonedChannels = {}

---@class beat.ytdl.DownloadsService: beat.ServiceInstance
---@field app beat.App
---@field library beat.LibraryService
---@field settings beat.SettingsService
---@field toasts beat.ToastsService
---@field emit fun(message: unknown): unknown
---@field bundleFile string?
---@field jobs beat.ytdl.DownloadStatus[]
---@field nextId number
---@field running beat.ytdl.DownloadStatus?
---@field dirty boolean
---@field queueSaved string?
---@field pendingResume boolean
---@field cacheDir string
---@field thumbDir string
---@field search beat.ytdl.SearchState
---@field preview beat.ytdl.PreviewState?
---@field previewToken number
---@field previewHandle threading.PoolHandle?
---@field previewJobToken number?
---@field pools table<string, threading.Pool>
---@field thumbs table<string, beat.ytdl.ThumbEntry>
---@field thumbQueue { key: string, url: string, path: string }[]
---@field thumbInflight { key: string, url: string, path: string }[]?
---@field thumbHandle threading.PoolHandle?
local Service = {}
Service.__index = Service

-- The plugin's service module. `bundleFile` is filled in by `setup` from `handle.file`, because
-- the worker has to load the bundle from the path the app loaded it from. `instance` lets the
-- plugin's page read the current service without a private service lookup on the app.
---@class beat.ytdl.DownloadsModule: beat.Service
---@field bundleFile string?
---@field instance beat.ytdl.DownloadsService?
local Downloads = {}
Downloads.needs = { "app", "library", "settings", "toasts", "emit" }

local SEARCH_DEBOUNCE = 0.35
local SEARCH_LIMIT = 20
local THUMB_BATCH = 20

---@type table<string, string>
local STATUS_TEXT = {
	queued = "Queued",
	starting = "Starting…",
	downloading = "Downloading",
	adding = "Adding to library…",
	done = "Done",
	cancelled = "Cancelled",
	cancelling = "Cancelling…",
	error = "Failed"
}

---@type table<string, string>
local FORMAT_NAMES = { webm = "Opus (.opus)", m4a = "AAC (m4a)" }

---@return boolean
local function coverWriteEnabled()
	local features = beatApi.features
	return type(features) == "table" and features.coverWrite == true
end

---@param value unknown
---@return value is beat.ytdl.WorkerEvent
local function isWorkerEvent(value)
	if type(value) ~= "table" then return false end
	return type(value.kind) == "string" and type(value.id) == "number"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.EnqueueMessage
local function isEnqueue(message)
	return message.type == "ytdl:enqueue"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.CancelMessage
local function isCancel(message)
	return message.type == "ytdl:cancel"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.DismissMessage
local function isDismiss(message)
	return message.type == "ytdl:dismiss"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.DownloadAgainMessage
local function isDownloadAgain(message)
	return message.type == "ytdl:downloadAgain"
end

---@param message beat.AnyMessage
---@return message is beat.ytdl.ClearMessage
local function isClear(message)
	return message.type == "ytdl:clear"
end

---@param p string
---@return string
local function normalized(p)
	local result = path.normalize(p)
	if type(result) == "string" then return result end
	return p
end

---@param job beat.ytdl.DownloadStatus
local function updateDownloadingText(job)
	local fraction = byteFormat.fraction(job.received, job.total)
	if fraction == nil then
		job.statusText = "Downloading"
	else
		job.statusText = "Downloading " .. tostring(math.floor(fraction * 100 + 0.5)) .. "%"
	end
end

---@param job beat.ytdl.DownloadStatus
---@param status beat.ytdl.DownloadStatus["status"]
local function setStatus(job, status)
	job.status = status
	if status == "downloading" then
		updateDownloadingText(job)
	else
		job.statusText = STATUS_TEXT[status] or status
	end
end

---@param self beat.ytdl.DownloadsService
---@param job beat.ytdl.DownloadStatus
---@param message string
local function fail(self, job, message)
	job.error = message
	job.detail = message
	job.final = true
	setStatus(job, "error")
	self:saveQueue()
end

---@param job beat.ytdl.DownloadStatus
---@return string
local function startedLabel(job)
	local artist = job.artist or ""
	local title = job.title or ""
	if artist ~= "" and title ~= "" then return artist .. " – " .. title end
	if title ~= "" then return title end
	if artist ~= "" then return artist end
	return job.input
end

---@param job beat.ytdl.DownloadStatus
local function closeChannels(job)
	if job.closed then return end
	job.closed = true
	job.events:close()
	job.cancel:close()
end

local QUEUE_FILE = "queue.tsv"
local QUEUE_HEADER = "ytdl-queue-1"

---@param value string
---@return string
local function escapeQueueValue(value)
	return (value:gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"):gsub("\r", "\\r"))
end

---@param value string
---@return string
local function unescapeQueueValue(value)
	return (value:gsub("\\(.)", function(char)
		if char == "t" then return "\t" end
		if char == "n" then return "\n" end
		if char == "r" then return "\r" end
		if char == "\\" then return "\\" end
		return char
	end))
end

---@param value unknown
---@return string
local function queueText(value)
	if value == nil then return "-" end
	return "=" .. escapeQueueValue(tostring(value))
end

---@param field string?
---@return string?
local function readQueueText(field)
	if field == nil or field == "-" then return nil end
	if field:sub(1, 1) == "=" then field = field:sub(2) end
	return unescapeQueueValue(field)
end

---@param value unknown
---@return string
local function queueNumber(value)
	if type(value) ~= "number" then return "-" end
	return tostring(value)
end

---@param field string?
---@return number?
local function readQueueNumber(field)
	if field == nil or field == "-" then return nil end
	return tonumber(field)
end

---@param value unknown
---@return string
local function queueBool(value)
	return value == true and "1" or "0"
end

---@param field string?
---@return boolean
local function readQueueBool(field)
	return field == "1"
end

---@param line string
---@return string[]
local function splitQueueFields(line)
	local fields = {}
	local at = 1
	while true do
		local tab = line:find("\t", at, true)
		if tab == nil then
			fields[#fields + 1] = line:sub(at)
			return fields
		end
		fields[#fields + 1] = line:sub(at, tab - 1)
		at = tab + 1
	end
end

---@param job beat.ytdl.DownloadStatus
---@return string
local function encodeQueueJob(job)
	local playlist = job.playlistInfo
	local fields = {
		queueNumber(job.id),
		queueText(job.kind),
		queueText(job.input),
		queueText(job.videoId),
		queueBool(job.playlist),
		queueText(job.container),
		queueText(job.dir),
		queueText(job.subfolder),
		queueBool(job.coverWrite),
		queueBool(job.cropCover),
		queueNumber(job.trackCount),
		queueText(job.label),
		queueText(job.title),
		queueText(job.artist),
		queueText(job.author),
		queueText(playlist ~= nil and playlist.id or nil),
		queueText(playlist ~= nil and playlist.title or nil),
		queueText(playlist ~= nil and playlist.channel or nil),
		queueText(playlist ~= nil and playlist.thumbnail or nil),
		queueNumber(job.items ~= nil and #job.items or 0)
	}
	if job.items ~= nil then
		for _, item in ipairs(job.items) do
			fields[#fields + 1] = queueText(item.id)
			fields[#fields + 1] = queueText(item.title)
			fields[#fields + 1] = queueText(item.channel)
			fields[#fields + 1] = queueNumber(item.duration)
			fields[#fields + 1] = queueNumber(item.index)
		end
	end
	return table.concat(fields, "\t")
end

---@param line string
---@param cacheDir string
---@return beat.ytdl.DownloadStatus?
local function decodeQueueJob(line, cacheDir)
	local fields = splitQueueFields(line)
	local at = 0
	---@return string?
	local function take()
		at = at + 1
		return fields[at]
	end
	local id = readQueueNumber(take())
	if id == nil then return nil end
	local kind = readQueueText(take())
	local input = readQueueText(take())
	if input == nil or input == "" then return nil end
	local videoId = readQueueText(take())
	local playlistFlag = readQueueBool(take())
	local containerText = readQueueText(take())
	---@type "webm"|"m4a"
	local container = containerText == "m4a" and "m4a" or "webm"
	local dir = readQueueText(take())
	if dir == nil or dir == "" then return nil end
	local subfolder = readQueueText(take())
	local coverWrite = readQueueBool(take())
	local cropCover = readQueueBool(take())
	local trackCount = readQueueNumber(take())
	local label = readQueueText(take())
	local title = readQueueText(take())
	local artist = readQueueText(take())
	local author = readQueueText(take())
	local playlistId = readQueueText(take())
	local playlistTitle = readQueueText(take())
	local playlistChannel = readQueueText(take())
	local playlistThumbnail = readQueueText(take())
	---@type beat.ytdl.PlaylistInfo?
	local playlistInfo = nil
	if playlistFlag or playlistId ~= nil or playlistTitle ~= nil or playlistChannel ~= nil or playlistThumbnail ~= nil then
		playlistInfo = {
			id = playlistId or "",
			title = playlistTitle or "",
			channel = playlistChannel,
			thumbnail = playlistThumbnail
		}
	end
	local itemCount = readQueueNumber(take()) or 0
	---@type beat.ytdl.PlaylistItem[]?
	local items = nil
	if itemCount > 0 then
		items = {}
		for number = 1, itemCount do
			local itemId = readQueueText(take())
			if itemId == nil or itemId == "" then return nil end
			items[number] = {
				id = itemId,
				title = readQueueText(take()) or "",
				channel = readQueueText(take()),
				duration = readQueueNumber(take()),
				index = readQueueNumber(take()) or number
			}
		end
	end

	local events = threading.channel()
	local cancel = threading.channel()
	---@type beat.ytdl.CancelMessage
	local cancelMessage = { type = "ytdl:cancel", custom = true, id = id }
	---@type beat.ytdl.DismissMessage
	local dismissMessage = { type = "ytdl:dismiss", custom = true, id = id }
	---@type beat.ytdl.DownloadAgainMessage
	local downloadAgainMessage = { type = "ytdl:downloadAgain", custom = true, id = id }
	---@type beat.ytdl.DownloadStatus
	local job = {
		id = id,
		kind = kind == "playlist" and "playlist" or "video",
		input = input,
		videoId = videoId,
		playlist = playlistFlag or kind == "playlist",
		skipped = 0,
		resumed = true,
		container = container,
		status = "queued",
		statusText = "Resumed",
		label = label ~= nil and label ~= "" and label or input,
		title = title,
		artist = artist,
		author = author,
		detail = FORMAT_NAMES[container],
		received = 0,
		total = nil,
		cancelRequested = false,
		final = false,
		closed = false,
		dir = dir,
		subfolder = subfolder or "",
		cacheDir = cacheDir,
		coverWrite = coverWrite,
		cropCover = cropCover,
		playlistInfo = playlistInfo,
		items = items,
		trackCount = trackCount,
		cancelMessage = cancelMessage,
		dismissMessage = dismissMessage,
		downloadAgainMessage = downloadAgainMessage,
		events = events,
		cancel = cancel,
		eventAddress = events:address(),
		cancelAddress = cancel:address()
	}
	return job
end

---@param job beat.ytdl.DownloadStatus
---@return boolean
local function unfinishedJob(job)
	if job.cancelRequested then return false end
	local status = job.status
	return status == "queued" or status == "starting" or status == "downloading" or status == "adding"
end

---@param job beat.ytdl.DownloadStatus
---@return string
local function jobAlbumFolder(job)
	if job.kind == "playlist" or job.playlist == true then
		local playlist = job.playlistInfo
		local folder = naming.playlistFolder(playlist and playlist.title, playlist and playlist.id)
		return path.join(job.dir, folder)
	end
	return job.dir
end

---@param folder string
local function removeFolderTemps(folder)
	if type(folder) ~= "string" or folder == "" then return end
	local okDir, isDir = pcall(fs.isdir, folder)
	if not okDir or not isDir then return end
	local iter = fs.readdir(folder)
	if iter == nil then return end
	while true do
		local entry = iter()
		if entry == nil then break end
		local name = entry.name
		if type(name) == "string" and name:sub(1, 1) == "." then
			local temp = name:find(".part", 1, true) ~= nil or name:find(".treble-write", 1, true) ~= nil
			if temp then pcall(fs.delete, path.join(folder, name)) end
		end
	end
end

---@param self beat.ytdl.DownloadsService
---@return boolean
local function restoreQueue(self)
	local file = path.join(self.cacheDir, QUEUE_FILE)
	local text = fs.read(file)
	if type(text) ~= "string" then return false end
	self.queueSaved = text
	-- Raw streams of downloads a crash interrupted wait in the private folder yt downloads into.
	removeFolderTemps(path.join(self.cacheDir, "partial"))
	local restored = false
	for line in text:gmatch("[^\r\n]+") do
		if line ~= QUEUE_HEADER then
			local ok, job = pcall(decodeQueueJob, line, self.cacheDir)
			if ok and job ~= nil then
				self.jobs[#self.jobs + 1] = job
				if job.id >= self.nextId then self.nextId = job.id + 1 end
				removeFolderTemps(jobAlbumFolder(job))
				restored = true
			end
		end
	end
	return restored
end

---@param self beat.ytdl.DownloadsService
function Service:saveQueue()
	local lines = { QUEUE_HEADER }
	for _, job in ipairs(self.jobs) do
		if unfinishedJob(job) then lines[#lines + 1] = encodeQueueJob(job) end
	end
	local content = table.concat(lines, "\n") .. "\n"
	if content == self.queueSaved then return end
	local file = path.join(self.cacheDir, QUEUE_FILE)
	pcall(fs.mkdirAll, self.cacheDir)
	local called, written = pcall(fs.write, file, content)
	if called and written ~= false then self.queueSaved = content end
end

---@param library beat.Library
---@param wanted string
---@return beat.Track?
local function findTrack(library, wanted)
	local want = normalized(wanted)
	local tracks = library.tracks
	for at = 1, #tracks do
		local track = tracks[at]
		if normalized(track.path) == want then return track end
	end
	return nil
end

-- Each worker kind keeps one persistent Lua state (a pool of one): the bundle, its native
-- libraries and the JIT traces are loaded once and the state stays alive between jobs, so a state
-- that finishes a job never unloads a library another state is still using. Ranking (search) runs
-- on one worker at a time; a newer query cancels the old ranking and waits for that worker to
-- finish before it starts.
---@param bundleFile string
---@return fun(job: beat.ytdl.WorkerJob): ...
local function makeRunner(bundleFile)
	local loaded = false
	return function(job)
		if not loaded then
			rawset(_G, "LDE_PRELOAD_ONLY", true)
			local ok, err = pcall(dofile, bundleFile)
			rawset(_G, "LDE_PRELOAD_ONLY", nil)
			if not ok then return nil, tostring(err) end
			loaded = true
		end
		local worker = require("beat-ytdl.worker")
		return worker.run(job)
	end
end

---@param self beat.ytdl.DownloadsService
---@param kind "search"|"preview"|"thumbnails"|"download"
---@return threading.Pool?
---@return string?
local function ensurePool(self, kind)
	local pool = self.pools[kind]
	if pool ~= nil then return pool end
	local bundleFile = self.bundleFile
	if bundleFile == nil or bundleFile == "" then return nil, "The plugin was not loaded from a bundle file" end
	local ok, created = pcall(threading.pool, 1, makeRunner(bundleFile))
	if not ok then return nil, tostring(created) end
	self.pools[kind] = created
	return created
end

---@param self beat.ytdl.DownloadsService
---@param kind "search"|"preview"|"thumbnails"|"download"
---@param job table
---@return threading.PoolHandle?
---@return string?
local function runPooled(self, kind, job)
	local pool, err = ensurePool(self, kind)
	if pool == nil then return nil, err end
	local ok, handle = pcall(pool.run, pool, job)
	if not ok then return nil, tostring(handle) end
	if handle == nil then return nil, "the worker is busy" end
	return handle
end

---@param self beat.ytdl.DownloadsService
---@param job beat.ytdl.DownloadStatus
local function startJob(self, job)
	setStatus(job, "starting")
	---@type beat.ytdl.WorkerJob
	local threadJob = {
		op = "download",
		id = job.id,
		kind = job.kind,
		input = job.input,
		videoId = job.videoId,
		playlist = job.playlist,
		playlistInfo = job.playlistInfo,
		items = job.items,
		trackCount = job.trackCount,
		container = job.container,
		dir = job.dir,
		cacheDir = job.cacheDir,
		subfolder = job.subfolder,
		coverWrite = job.coverWrite,
		cropCover = job.cropCover,
		eventsAddress = job.eventAddress,
		cancelAddress = job.cancelAddress
	}
	local spawned, spawnErr = runPooled(self, "download", threadJob)
	if spawned == nil then
		fail(self, job, spawnErr or "could not start the download thread")
		closeChannels(job)
		return
	end
	job.handle = spawned
	self.running = job
end

---@param deps {
--- app: beat.App,
--- library: beat.LibraryService,
--- settings: beat.SettingsService,
--- toasts: beat.ToastsService,
--- emit: fun(message: unknown): unknown
--- }
---@return beat.ytdl.DownloadsService
function Downloads.new(deps)
	local self = setmetatable({
		app = deps.app,
		library = deps.library,
		settings = deps.settings,
		toasts = deps.toasts,
		emit = deps.emit,
		bundleFile = Downloads.bundleFile,
		jobs = {},
		nextId = 1,
		running = nil,
		dirty = false,
		queueSaved = nil,
		pendingResume = false,
		cacheDir = path.join(paths.directory(), "ytdl-cache"),
		thumbDir = path.join(path.join(paths.directory(), "ytdl-cache"), "thumbs"),
		search = {
			query = "",
			kind = "playlist",
			items = {},
			continuation = nil,
			loading = false,
			error = nil,
			token = 0,
			handle = nil,
			pending = false,
			pendingAt = nil,
			requestQuery = nil,
			append = false
		},
		preview = nil,
		previewToken = 0,
		previewHandle = nil,
		previewJobToken = 0,
		pools = {},
		thumbs = {},
		thumbQueue = {},
		thumbInflight = nil,
		thumbHandle = nil
	}, Service)
	if restoreQueue(self) then self.pendingResume = true end
	Downloads.instance = self
	return self
end

---@param key string
---@param url string
function Service:requestThumbnail(key, url)
	if type(key) ~= "string" or key == "" or type(url) ~= "string" or url == "" then return end
	if self.thumbs[key] ~= nil then return end
	local dest = path.join(self.thumbDir, naming.cacheKey(key) .. ".jpg")
	if fs.isfile(dest) then
		self.thumbs[key] = { key = key, url = url, path = dest, state = "done" }
		return
	end
	self.thumbs[key] = { key = key, url = url, path = dest, state = "loading" }
	self.thumbQueue[#self.thumbQueue + 1] = { key = key, url = url, path = dest }
end

---@param items beat.ytdl.YtSearchItem[]
function Service:requestSearchThumbnails(items)
	for _, item in ipairs(items) do
		local id = type(item.id) == "string" and item.id or ""
		if id ~= "" then
			local thumb = type(item.thumbnail) == "string" and item.thumbnail or nil
			if (thumb == nil or thumb == "") and item.kind == "video" then thumb = meta.videoThumbnail(id) end
			if thumb ~= nil then self:requestThumbnail(id, thumb) end
		end
	end
end

---@param key string
---@return string?
function Service:thumbnailPath(key)
	local entry = self.thumbs[key]
	if entry ~= nil and entry.state == "done" then return entry.path end
	return nil
end

---@param self beat.ytdl.DownloadsService
---@param req beat.ytdl.SearchRequest
local function startSearchJob(self, req)
	local s = self.search
	local clean = searchRules.cleanQuery(req.query)
	local workerQuery = req.kind == "playlist" and searchRules.albumQuery(req.query) or clean
	local cancel = threading.channel()
	local handle, err = runPooled(self, "search", {
		op = "search",
		query = workerQuery,
		kind = req.kind,
		limit = SEARCH_LIMIT,
		continuation = req.continuation,
		cacheDir = self.cacheDir,
		cancelAddress = cancel:address()
	})
	if handle == nil then
		cancel:close()
		s.loading = false
		s.error = err or "Could not start the search"
		self.dirty = true
		return
	end
	s.handle = handle
	s.cancel = cancel
	s.jobToken = req.token
end

---@param query string
---@param kind "video"|"playlist"
---@param continuation string?
---@param append boolean
function Service:beginSearch(query, kind, continuation, append)
	local s = self.search
	local clean = searchRules.cleanQuery(query)
	s.token = s.token + 1
	s.kind = kind
	s.requestQuery = query
	s.append = append == true
	s.error = nil
	if not append then
		s.items = {}
		s.continuation = nil
	end
	self.dirty = true
	if clean == "" then
		s.loading = false
		s.queuedJob = nil
		if s.cancel ~= nil then s.cancel:push(true) end
		return
	end
	---@type beat.ytdl.SearchRequest
	local req = {
		query = query,
		kind = kind,
		continuation = continuation,
		append = append == true,
		token = s.token
	}
	s.loading = true
	if s.handle ~= nil then
		-- One ranking worker at a time: cancel the running one and start the latest query as
		-- soon as it has unwound, discarding the old answer.
		s.queuedJob = req
		if s.cancel ~= nil then s.cancel:push(true) end
	else
		startSearchJob(self, req)
	end
end

---@param self beat.ytdl.DownloadsService
local function startPreview(self)
	local preview = self.preview
	if preview == nil or preview.started or self.previewHandle ~= nil then return end
	preview.started = true
	local handle, err = runPooled(self, "preview", {
		op = "playlist",
		input = preview.input,
		cacheDir = self.cacheDir
	})
	if handle == nil then
		preview.loading = false
		preview.error = err or "Could not load the playlist"
		self.dirty = true
		return
	end
	self.previewHandle = handle
	self.previewJobToken = preview.token
end

---@param input string
function Service:openPlaylist(input)
	local text = meta.trim(input)
	self.previewToken = self.previewToken + 1
	---@type beat.ytdl.PreviewState
	local preview = {
		input = text,
		token = self.previewToken,
		started = false,
		loading = true,
		error = nil,
		playlist = nil,
		selected = {}
	}
	self.preview = preview
	self.dirty = true
	if self.previewHandle == nil then startPreview(self) end
end

---@param job beat.ytdl.DownloadStatus
---@param event beat.ytdl.WorkerEvent
---@return boolean changed
function Service:handleEvent(job, event)
	if event.kind == "started" then
		if type(event.title) == "string" then job.title = event.title end
		if type(event.artist) == "string" then job.artist = event.artist end
		if type(event.author) == "string" then job.author = event.author end
		if type(event.videoTitle) == "string" then job.videoTitle = event.videoTitle end
		if type(event.path) == "string" then job.path = event.path end
		if type(event.dir) == "string" then job.dir = event.dir end
		if event.playlist == true then job.playlist = true end
		local container = event.container
		if container == "webm" then
			job.container = "webm"
		elseif container == "m4a" then
			job.container = "m4a"
		end
		if job.playlist then
			job.label = job.title ~= nil and job.title ~= "" and job.title or startedLabel(job)
		else
			job.label = startedLabel(job)
		end
		job.detail = FORMAT_NAMES[job.container]
		if not job.cancelRequested then setStatus(job, "downloading") end
		return true
	elseif event.kind == "track" then
		if type(event.index) == "number" then job.trackIndex = event.index end
		if type(event.count) == "number" then job.trackCount = event.count end
		if type(event.title) == "string" then job.trackTitle = event.title end
		job.received = 0
		job.total = nil
		local prefix = job.trackIndex ~= nil and ("Track " .. tostring(job.trackIndex))
			.. (job.trackCount ~= nil and (" of " .. tostring(job.trackCount)) or "") or ""
		if job.trackTitle ~= nil and job.trackTitle ~= "" then
			prefix = (prefix ~= "" and (prefix .. " · ") or "") .. job.trackTitle
		end
		if event.skipped == true then prefix = prefix .. " · already in your library" end
		job.detail = prefix
		if not job.cancelRequested then setStatus(job, "downloading") end
		return true
	elseif event.kind == "progress" then
		if type(event.received) == "number" then job.received = event.received end
		if type(event.total) == "number" then job.total = event.total end
		local bytes
		if job.total ~= nil then
			bytes = byteFormat.bytes(job.received) .. " of " .. byteFormat.bytes(job.total)
		else
			bytes = byteFormat.bytes(job.received)
		end
		if job.playlist and job.trackIndex ~= nil then
			job.detail = "Track " .. tostring(job.trackIndex)
				.. (job.trackCount ~= nil and (" of " .. tostring(job.trackCount)) or "")
				.. " · " .. bytes
		else
			job.detail = bytes
		end
		if not job.cancelRequested then setStatus(job, "downloading") end
		return true
	elseif event.kind == "done" then
		if type(event.path) == "string" then job.path = event.path end
		if type(event.dir) == "string" then job.dir = event.dir end
		if type(event.title) == "string" then job.title = event.title end
		if type(event.artist) == "string" then job.artist = event.artist end
		if type(event.author) == "string" then job.author = event.author end
		if type(event.videoTitle) == "string" then job.videoTitle = event.videoTitle end
		if event.playlist == true then job.playlist = true end
		if type(event.skippedCount) == "number" then job.skipped = event.skippedCount end
		if type(event.tracks) == "table" then
			job.tracks = event.tracks
			job.trackCount = #event.tracks
		end
		local container = event.container
		if container == "webm" then
			job.container = "webm"
		elseif container == "m4a" then
			job.container = "m4a"
		end
		if job.playlist then
			job.label = job.title ~= nil and job.title ~= "" and job.title or startedLabel(job)
			local count = job.tracks ~= nil and #job.tracks or (job.trackCount or 0)
			job.detail = tostring(count) .. (count == 1 and " track" or " tracks")
		else
			job.label = startedLabel(job)
			job.detail = job.path ~= nil and path.basename(job.path) or nil
		end
		job.final = true
		setStatus(job, "adding")
		self.emit({ type = "libraryAddFolder", path = job.dir })
		return true
	elseif event.kind == "error" then
		fail(self, job, type(event.message) == "string" and event.message or "The download failed")
		return true
	elseif event.kind == "cancelled" then
		job.detail = "Cancelled"
		job.final = true
		job.cancelRequested = false
		setStatus(job, "cancelled")
		self:saveQueue()
		return true
	end
	return false
end

---@param job beat.ytdl.DownloadStatus
---@return boolean changed
function Service:drain(job)
	local changed = false
	local events = job.events
	for _ = 1, 256 do
		---@type unknown
		local raw = events:pop()
		if raw == nil then break end
		if isWorkerEvent(raw) then
			if self:handleEvent(job, raw) then changed = true end
		end
	end
	return changed
end

---@param job beat.ytdl.DownloadStatus
---@param library beat.Library
---@param track beat.Track?
function Service:finishJob(job, library, track)
	if track ~= nil then
		job.trackId = track.id
		local album = library:album(track.albumId)
		if album ~= nil then
			job.albumId = album.id
			job.albumTitle = album.title
			job.albumArtist = album.artist
		end
	end
	if job.playlist then
		local count = job.tracks ~= nil and #job.tracks or (job.trackCount or 0)
		local text = tostring(count) .. (count == 1 and " track" or " tracks")
		if job.skipped ~= nil and job.skipped > 0 then
			text = text .. ", " .. tostring(job.skipped) .. " already in your library"
		end
		if job.artist ~= nil and job.artist ~= "" then text = job.artist .. " · " .. text end
		job.detail = text
	else
		job.detail = job.path ~= nil and path.basename(job.path) or job.detail
	end
	job.final = true
	setStatus(job, "done")
	self.dirty = true
	self:saveQueue()
	if job.playlist and job.albumId ~= nil then
		local values = self.settings:plugin("ytdl")
		if values.autoMatch ~= false and self.app.registry:hasPlugin("musicbrainz") then
			self:emitMatch(job.albumId, true)
		end
	end
end

---@param albumId number
---@param auto boolean
function Service:emitMatch(albumId, auto)
	self.emit({
		type = "musicbrainz:matchAlbum",
		custom = true,
		albumId = albumId,
		auto = auto,
		source = "ytdl"
	})
end

--- The scanner finished adding a folder: attach the finished downloads that are now in the library.
-- The worker wrote every tag before each file got its final name, so the scan already grouped
-- the album and this only checks the files arrived and runs the MusicBrainz match. Called from
-- the plugin's `libraryChanged` listener.
function Service:libraryChanged()
	local library = self.library.current
	if library == nil then return end
	for _, job in ipairs(self.jobs) do
		if job.status == "adding" then
			if job.playlist then
				local downloads = job.tracks or {}
				local missing = nil
				local firstTrack = nil
				for _, item in ipairs(downloads) do
					local track = findTrack(library, item.path)
					if track == nil then
						missing = item.path
						break
					end
					if firstTrack == nil then firstTrack = track end
				end
				if missing ~= nil then
					local ext = path.extension(missing)
					fail(self, job, "The downloaded file is not a format the library can read (" .. tostring(ext) .. ")")
				elseif #downloads == 0 then
					fail(self, job, "The playlist downloaded no tracks")
				else
					self:finishJob(job, library, firstTrack)
				end
			else
				local jobPath = job.path
				if jobPath ~= nil then
					local track = findTrack(library, jobPath)
					if track ~= nil then
						self:finishJob(job, library, track)
					else
						local ext = path.extension(jobPath)
						fail(self, job, "The downloaded file is not a format the library can read (" .. tostring(ext) .. ")")
					end
				end
			end
			self.dirty = true
		end
	end
end

---@param input string
---@param formatValue unknown
function Service:enqueue(input, formatValue)
	local root = self.settings.values.root
	if type(root) ~= "string" or root == "" then
		self.toasts:show("Choose a music folder before downloading", "error")
		return
	end
	local links, invalid = url.parseList(input)
	if #invalid > 0 then
		self.toasts:show("Not a YouTube link: " .. invalid[1], "error")
		return
	end
	if #links == 0 then
		self.toasts:show("Paste a YouTube link to download", "error")
		return
	end
	if self.bundleFile == nil or self.bundleFile == "" then
		self.toasts:show("The plugin was not loaded from a bundle file", "error")
		return
	end

	local values = self.settings:plugin("ytdl")
	local container = naming.container(formatValue or values.format)
	local folder = naming.folder(values.subfolder)
	local dir = path.join(root, folder)
	local subfolder = type(values.subfolder) == "string" and values.subfolder or ""
	local cropCover = values.keepThumbnail ~= true
	local coverWrite = coverWriteEnabled()

	for _, link in ipairs(links) do
		local id = self.nextId
		self.nextId = id + 1
		local events = threading.channel()
		local cancel = threading.channel()
		---@type beat.ytdl.CancelMessage
		local cancelMessage = { type = "ytdl:cancel", custom = true, id = id }
		---@type beat.ytdl.DismissMessage
		local dismissMessage = { type = "ytdl:dismiss", custom = true, id = id }
		---@type beat.ytdl.DownloadAgainMessage
		local downloadAgainMessage = { type = "ytdl:downloadAgain", custom = true, id = id }
		---@type beat.ytdl.DownloadStatus
		local job = {
			id = id,
			kind = "video",
			input = link.input,
			videoId = link.id,
			playlist = false,
			skipped = 0,
			container = container,
			status = "queued",
			statusText = "Queued",
			label = link.input,
			detail = FORMAT_NAMES[container],
			received = 0,
			total = nil,
			cancelRequested = false,
			final = false,
			closed = false,
			dir = dir,
			subfolder = subfolder,
			cacheDir = self.cacheDir,
			coverWrite = coverWrite,
			cropCover = cropCover,
			cancelMessage = cancelMessage,
			dismissMessage = dismissMessage,
			downloadAgainMessage = downloadAgainMessage,
			events = events,
			cancel = cancel,
			eventAddress = events:address(),
			cancelAddress = cancel:address()
		}
		self.jobs[#self.jobs + 1] = job
	end
	self.dirty = true
	self:saveQueue()
	self:startNextQueued()
end

---@param formatValue unknown
function Service:downloadPlaylist(formatValue)
	local preview = self.preview
	local playlist = preview ~= nil and preview.playlist or nil
	if preview == nil or playlist == nil then
		self.toasts:show("Open a playlist before downloading it", "error")
		return
	end
	local root = self.settings.values.root
	if type(root) ~= "string" or root == "" then
		self.toasts:show("Choose a music folder before downloading", "error")
		return
	end
	if self.bundleFile == nil or self.bundleFile == "" then
		self.toasts:show("The plugin was not loaded from a bundle file", "error")
		return
	end

	local items = {}
	local allItems = playlist.items or {}
	for at, item in ipairs(allItems) do
		if preview.selected[at] == true then
			items[#items + 1] = {
				id = item.id,
				title = item.title,
				channel = item.channel,
				duration = item.duration,
				index = type(item.index) == "number" and item.index or at
			}
		end
	end
	if #items == 0 then
		self.toasts:show("Select at least one track to download", "error")
		return
	end

	local values = self.settings:plugin("ytdl")
	local container = naming.container(formatValue or values.format)
	local folder = naming.folder(values.subfolder)
	local dir = path.join(root, folder)
	local subfolder = type(values.subfolder) == "string" and values.subfolder or ""
	local cropCover = values.keepThumbnail ~= true
	local coverWrite = coverWriteEnabled()

	local id = self.nextId
	self.nextId = id + 1
	local events = threading.channel()
	local cancel = threading.channel()
	---@type beat.ytdl.CancelMessage
	local cancelMessage = { type = "ytdl:cancel", custom = true, id = id }
	---@type beat.ytdl.DismissMessage
	local dismissMessage = { type = "ytdl:dismiss", custom = true, id = id }
	---@type beat.ytdl.DownloadAgainMessage
	local downloadAgainMessage = { type = "ytdl:downloadAgain", custom = true, id = id }
	---@type beat.ytdl.PlaylistInfo
	local playlistInfo = {
		id = playlist.id,
		title = playlist.title,
		channel = playlist.channel,
		thumbnail = playlist.thumbnail
	}
	---@type beat.ytdl.DownloadStatus
	local job = {
		id = id,
		kind = "playlist",
		input = playlist.id ~= "" and playlist.id or preview.input,
		videoId = playlist.id,
		playlist = true,
		skipped = 0,
		playlistInfo = playlistInfo,
		items = items,
		trackCount = #allItems > 0 and #allItems or #items,
		container = container,
		status = "queued",
		statusText = "Queued",
		label = playlist.title ~= nil and playlist.title ~= "" and playlist.title or "Playlist",
		title = playlist.title,
		artist = playlist.channel,
		author = playlist.channel,
		detail = FORMAT_NAMES[container],
		received = 0,
		total = nil,
		cancelRequested = false,
		final = false,
		closed = false,
		dir = dir,
		subfolder = subfolder,
		cacheDir = self.cacheDir,
		coverWrite = coverWrite,
		cropCover = cropCover,
		cancelMessage = cancelMessage,
		dismissMessage = dismissMessage,
		downloadAgainMessage = downloadAgainMessage,
		events = events,
		cancel = cancel,
		eventAddress = events:address(),
		cancelAddress = cancel:address()
	}
	self.jobs[#self.jobs + 1] = job
	self.dirty = true
	self:saveQueue()
	self:startNextQueued()
end

--- Whether a finished album has something to repair: a failed or cancelled run, or a finished
--- run whose files are no longer all on disk (so Download again only replaces those).
---@param job beat.ytdl.DownloadStatus
---@return boolean
function Service:canDownloadAgain(job)
	if job.kind ~= "playlist" and job.playlist ~= true then return false end
	if job.status == "error" or job.status == "cancelled" then return #(job.items or {}) > 0 end
	if job.status ~= "done" then return false end
	local tracks = job.tracks
	if type(tracks) ~= "table" or #tracks == 0 then return false end
	for _, track in ipairs(tracks) do
		local file = type(track) == "table" and track.path or nil
		if type(file) == "string" and not fs.exists(file) then return true end
	end
	return false
end

--- Queues a finished card's job again with fresh channels: the worker skips the video ids still
--- on disk and only downloads the missing or failed ones.
---@param id number
function Service:downloadAgain(id)
	for _, job in ipairs(self.jobs) do
		if job.id == id then
			if job.status ~= "done" and job.status ~= "error" and job.status ~= "cancelled" then return end
			closeChannels(job)
			local events = threading.channel()
			local cancel = threading.channel()
			job.events = events
			job.cancel = cancel
			job.eventAddress = events:address()
			job.cancelAddress = cancel:address()
			job.closed = false
			job.final = false
			job.cancelRequested = false
			job.tracks = nil
			job.skipped = 0
			job.resumed = false
			job.error = nil
			job.path = nil
			job.trackId = nil
			job.albumId = nil
			job.albumTitle = nil
			job.albumArtist = nil
			job.received = 0
			job.total = nil
			job.trackIndex = nil
			job.trackTitle = nil
			job.detail = FORMAT_NAMES[job.container]
			job.status = "queued"
			job.statusText = "Queued"
			self.dirty = true
			self:saveQueue()
			self:startNextQueued()
			return
		end
	end
end

function Service:startNextQueued()
	if self.running ~= nil then return end
	for _, job in ipairs(self.jobs) do
		if job.status == "queued" then
			startJob(self, job)
			if self.running ~= nil then return end
		end
	end
end

---@param id number
function Service:cancelJob(id)
	for _, job in ipairs(self.jobs) do
		if job.id == id then
			if job.status == "queued" then
				job.detail = "Cancelled"
				setStatus(job, "cancelled")
				closeChannels(job)
				self.dirty = true
				self:saveQueue()
				return
			elseif job.status == "starting" or job.status == "downloading" then
				job.cancelRequested = true
				job.detail = "Cancelling…"
				setStatus(job, "cancelling")
				job.cancel:push(true)
				self.dirty = true
				self:saveQueue()
				return
			end
		end
	end
end

function Service:clearFinished()
	local kept = {}
	for _, job in ipairs(self.jobs) do
		local finished = job.status == "done" or job.status == "cancelled" or job.status == "error"
		if not finished then kept[#kept + 1] = job end
	end
	self.jobs = kept
	self.dirty = true
end

---@param id number
function Service:dismissJob(id)
	for at = #self.jobs, 1, -1 do
		local job = self.jobs[at]
		if job.id == id then
			local finished = job.status == "done" or job.status == "cancelled" or job.status == "error"
			if finished then
				table.remove(self.jobs, at)
				self.dirty = true
			end
			return
		end
	end
end

---@param albumId number
function Service:matchAlbum(albumId)
	if not self.app.registry:hasPlugin("musicbrainz") then return end
	local library = self.library.current
	if library == nil or library:album(albumId) == nil then
		self.toasts:show("The album is no longer in the library", "error")
		return
	end
	self:emitMatch(albumId, false)
end

---@param now number
---@return boolean? changed
---@return boolean|number? busy
function Service:step(now)
	local changed = self.dirty
	self.dirty = false
	local wait = nil
	---@param delay number
	local function soon(delay)
		if wait == nil or delay < wait then wait = delay end
	end

	if self.pendingResume then
		self.pendingResume = false
		self:startNextQueued()
		changed = true
	end

	-- Search: a debounced live search, the latest search thread, and thumbnails for its results.
	local search = self.search
	if search.pending then
		if search.pendingAt == nil then
			search.pendingAt = now + SEARCH_DEBOUNCE
			soon(SEARCH_DEBOUNCE)
		elseif now >= search.pendingAt then
			search.pending = false
			search.pendingAt = nil
			self:beginSearch(search.query, search.kind, nil, false)
			changed = true
		else
			soon(math.max(0.01, search.pendingAt - now))
		end
	end
	if search.handle ~= nil then
		local handle = search.handle
		if handle:done() then
			search.handle = nil
			local jobToken = search.jobToken
			local cancel = search.cancel
			search.cancel = nil
			local ok, result, err = pcall(handle.join, handle)
			if cancel ~= nil then cancel:close() end
			local queued = search.queuedJob
			search.queuedJob = nil
			if queued ~= nil then
				startSearchJob(self, queued)
				changed = true
				self.dirty = true
			elseif jobToken == search.token and search.loading then
				search.loading = false
				search.append = false
				if not ok then
					search.error = tostring(result)
				elseif result == nil then
					search.error = type(err) == "string" and err or "The search failed"
				else
					search.error = nil
					local resultTable = result
					local items = type(resultTable) == "table" and type(resultTable.items) == "table" and resultTable.items or {}
					if search.append then
						local seen = {}
						for _, item in ipairs(search.items) do
							if type(item) == "table" and item.id ~= nil then
								seen[tostring(item.kind) .. ":" .. tostring(item.id)] = true
							end
						end
						for _, item in ipairs(items) do
							if type(item) == "table" and item.id ~= nil then
								local key = tostring(item.kind) .. ":" .. tostring(item.id)
								if not seen[key] then
									seen[key] = true
									search.items[#search.items + 1] = item
								end
							end
						end
					else
						search.items = items
					end
					if search.kind == "playlist" then
						search.items = searchRules.rankItems(search.items, search.requestQuery or search.query, search.kind)
					end
					search.continuation = type(resultTable) == "table" and type(resultTable.continuation) == "string" and resultTable.continuation or nil
					self:requestSearchThumbnails(search.items)
				end
				changed = true
				self.dirty = true
			else
				-- Superseded or cleared while running: drop the answer.
				changed = true
				self.dirty = true
			end
		else
			soon(0.05)
		end
	end

	-- Playlist preview: the latest open-playlist lookup.
	local preview = self.preview
	if self.previewHandle ~= nil then
		local handle = self.previewHandle
		if handle:done() then
			self.previewHandle = nil
			local jobToken = self.previewJobToken
			local ok, result, err = pcall(handle.join, handle)
			if preview ~= nil and jobToken == preview.token then
				preview.loading = false
				if not ok then
					preview.error = tostring(result)
				elseif result == nil then
					preview.error = type(err) == "string" and err or "Could not load the playlist"
				else
					local playlist = result
					preview.playlist = playlist
					preview.error = nil
					preview.selected = {}
					local items = type(playlist.items) == "table" and playlist.items or {}
					for at = 1, #items do preview.selected[at] = true end
					if type(playlist.thumbnail) == "string" and playlist.thumbnail ~= "" then
						self:requestThumbnail(tostring(playlist.id or "playlist"), playlist.thumbnail)
					end
					for _, item in ipairs(items) do
						local id = type(item.id) == "string" and item.id or ""
						local thumb = id ~= "" and meta.videoThumbnail(id) or nil
						if thumb ~= nil then self:requestThumbnail(id, thumb) end
					end
				end
				changed = true
				self.dirty = true
			else
				changed = true
				self.dirty = true
			end
		else
			soon(0.05)
		end
	end
	if preview ~= nil and not preview.started then
		startPreview(self)
		if self.previewHandle ~= nil then soon(0.05) end
	end

	-- Thumbnails: one worker downloads a batch of small JPEGs into the cache folder.
	if self.thumbHandle ~= nil then
		local handle = self.thumbHandle
		if handle:done() then
			self.thumbHandle = nil
			local inflight = self.thumbInflight or {}
			self.thumbInflight = nil
			local ok, results = pcall(handle.join, handle)
			if ok and type(results) == "table" then
				for _, item in ipairs(results) do
					if type(item) == "table" and type(item.key) == "string" then
						local entry = self.thumbs[item.key]
						if entry ~= nil and entry.state == "loading" then
							entry.state = item.ok == true and "done" or "failed"
						end
					end
				end
			else
				for _, item in ipairs(inflight) do
					local entry = self.thumbs[item.key]
					if entry ~= nil and entry.state == "loading" then entry.state = "failed" end
				end
			end
			changed = true
		else
			soon(0.05)
		end
	end
	if self.thumbHandle == nil and #self.thumbQueue > 0 then
		local batch = {}
		local count = math.min(#self.thumbQueue, THUMB_BATCH)
		for at = 1, count do
			batch[at] = self.thumbQueue[at]
		end
		for _ = 1, count do table.remove(self.thumbQueue, 1) end
		local handle, err = runPooled(self, "thumbnails", {
			op = "thumbnails",
			thumbnails = batch,
			cacheDir = self.cacheDir
		})
		if handle == nil then
			for _, item in ipairs(batch) do
				local entry = self.thumbs[item.key]
				if entry ~= nil then entry.state = "failed" end
			end
			self.dirty = true
			changed = true
		else
			self.thumbHandle = handle
			self.thumbInflight = batch
			soon(0.05)
		end
	end

	-- Downloads: one worker thread at a time.
	local running = self.running
	if running ~= nil then
		if self:drain(running) then changed = true end
		local handle = running.handle
		if handle ~= nil and handle:done() then
			local joined, result, workerErr = pcall(handle.join, handle)
			running.handle = nil
			self.running = nil
			if self:drain(running) then changed = true end
			if not running.final then
				if not joined then
					fail(self, running, tostring(result))
				elseif type(workerErr) == "string" and workerErr ~= "" then
					fail(self, running, workerErr)
				elseif type(result) == "string" and result ~= "" then
					fail(self, running, result)
				else
					fail(self, running, "The download ended without a result")
				end
				changed = true
			end
			closeChannels(running)
			self:startNextQueued()
		elseif handle ~= nil then
			soon(0.05)
		end
	elseif #self.jobs > 0 then
		self:startNextQueued()
	end

	if self.dirty then
		changed = true
		self.dirty = false
	end

	local active = self.running ~= nil
	if not active then
		for _, job in ipairs(self.jobs) do
			if job.status == "queued" or job.status == "adding" then
				active = true
				break
			end
		end
	end
	if search.loading or search.pending or search.handle ~= nil or search.queuedJob ~= nil then active = true end
	if preview ~= nil and (preview.loading or self.previewHandle ~= nil) then active = true end
	if self.thumbHandle ~= nil or #self.thumbQueue > 0 then active = true end
	if active then soon(0.05) end
	if wait == nil then return changed or nil, false end
	return changed or nil, wait
end

--- Cancels and lets go of every thread without waiting for a stalled network transfer: the
-- process may be closing and a 60-second curl timeout is not something shutdown can wait out.
function Service:shutdown()
	local busy = false
	for _, job in ipairs(self.jobs) do
		if job.status == "queued" then
			job.detail = "Cancelled"
			setStatus(job, "cancelled")
		elseif job.status == "starting" or job.status == "downloading" or job.status == "cancelling" then
			job.cancelRequested = true
			job.cancel:push(true)
		end
		local handle = job.handle
		local live = false
		if handle ~= nil then
			job.handle = nil
			if handle:done() then
				pcall(handle.join, handle)
			else
				live = true
				busy = true
			end
		end
		if live then
			-- The worker may not have attached its channel references yet; closing the creator's
			-- side now would free them under it. Keep the job (and its channels) for the rest of
			-- the process, as before; the worker closes its own references.
			abandonedJobs[#abandonedJobs + 1] = job
		else
			closeChannels(job)
		end
	end
	local search = self.search
	search.queuedJob = nil
	if search.handle ~= nil then
		local handle = search.handle
		search.handle = nil
		if search.cancel ~= nil then search.cancel:push(true) end
		if handle:done() then
			pcall(handle.join, handle)
			if search.cancel ~= nil then search.cancel:close() end
		else
			busy = true
			if search.cancel ~= nil then abandonedChannels[#abandonedChannels + 1] = search.cancel end
		end
		search.cancel = nil
	end
	if self.previewHandle ~= nil then
		local handle = self.previewHandle
		self.previewHandle = nil
		if handle:done() then
			pcall(handle.join, handle)
		else
			busy = true
		end
	end
	if self.thumbHandle ~= nil then
		local handle = self.thumbHandle
		self.thumbHandle = nil
		if handle:done() then
			pcall(handle.join, handle)
		else
			busy = true
		end
	end
	-- Persistent worker states stay alive together: closing one while another job still runs
	-- could unload a library that job uses. When every worker is idle they all close cleanly;
	-- when one is still in a transfer the process ends with them, as before.
	if not busy then
		for _, pool in pairs(self.pools) do pcall(pool.close, pool) end
	end
	self.pools = {}
	self.running = nil
	self.jobs = {}
	self.dirty = true
end

function Service:close()
	self:shutdown()
end

function Service:release()
	self:shutdown()
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onQuery(self, message)
	if message.type ~= "ytdl:query" then return end
	local value = type(message.value) == "string" and message.value or ""
	local s = self.search
	s.query = value
	s.error = nil
	s.pendingAt = nil
	if meta.trim(value) == "" or url.isLink(value) then
		s.pending = false
		s.token = s.token + 1
		s.loading = false
		s.queuedJob = nil
		if s.cancel ~= nil then s.cancel:push(true) end
		s.items = {}
		s.continuation = nil
	else
		s.pending = true
	end
	self.dirty = true
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onSearch(self, message)
	if message.type ~= "ytdl:search" then return end
	local s = self.search
	local kind = message.kind == "video" and "video" or "playlist"
	local query = type(message.query) == "string" and message.query or s.query
	s.query = query
	s.kind = kind
	s.pending = false
	s.pendingAt = nil
	if meta.trim(query) == "" or url.isLink(query) then
		s.token = s.token + 1
		s.loading = false
		s.queuedJob = nil
		if s.cancel ~= nil then s.cancel:push(true) end
		s.items = {}
		s.continuation = nil
		self.dirty = true
		return
	end
	self:beginSearch(query, kind, nil, false)
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onSearchMore(self, message)
	if message.type ~= "ytdl:searchMore" then return end
	local s = self.search
	if s.continuation == nil or s.loading then return end
	if meta.trim(s.query) == "" or url.isLink(s.query) then return end
	self:beginSearch(s.query, s.kind, s.continuation, true)
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onKind(self, message)
	if message.type ~= "ytdl:kind" then return end
	local kind = message.kind == "video" and "video" or "playlist"
	local s = self.search
	s.kind = kind
	s.pending = false
	s.pendingAt = nil
	if meta.trim(s.query) == "" or url.isLink(s.query) then
		s.token = s.token + 1
		s.items = {}
		s.continuation = nil
		s.loading = false
		s.queuedJob = nil
		if s.cancel ~= nil then s.cancel:push(true) end
		self.dirty = true
		return
	end
	self:beginSearch(s.query, kind, nil, false)
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onOpenPlaylist(self, message)
	if message.type ~= "ytdl:openPlaylist" then return end
	self:openPlaylist(message.input)
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onClosePlaylist(self, message)
	if message.type ~= "ytdl:closePlaylist" then return end
	self.preview = nil
	self.dirty = true
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onToggleTrack(self, message)
	if message.type ~= "ytdl:toggleTrack" then return end
	local preview = self.preview
	if preview == nil or preview.playlist == nil then return end
	local index = message.index
	local items = preview.playlist.items or {}
	if type(index) ~= "number" or items[index] == nil then return end
	preview.selected[index] = not (preview.selected[index] == true)
	self.dirty = true
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onSelectAll(self, message)
	if message.type ~= "ytdl:selectAll" then return end
	local preview = self.preview
	if preview == nil or preview.playlist == nil then return end
	local items = preview.playlist.items or {}
	local value = message.value == true
	for at = 1, #items do preview.selected[at] = value end
	self.dirty = true
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onDownloadPlaylist(self, message)
	if message.type ~= "ytdl:downloadPlaylist" then return end
	self:downloadPlaylist(message.format)
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onEnqueue(self, message)
	if isEnqueue(message) then self:enqueue(message.input, message.format) end
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onCancel(self, message)
	if isCancel(message) then self:cancelJob(message.id) end
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onDismiss(self, message)
	if isDismiss(message) then self:dismissJob(message.id) end
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onDownloadAgain(self, message)
	if isDownloadAgain(message) then self:downloadAgain(message.id) end
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onClear(self, message)
	if isClear(message) then self:clearFinished() end
end

---@param self beat.ytdl.DownloadsService
---@param message beat.AnyMessage
local function onMatchAlbum(self, message)
	if message.type ~= "ytdl:matchAlbum" then return end
	self:matchAlbum(message.albumId)
end

Downloads.on = {
	["ytdl:query"] = onQuery,
	["ytdl:search"] = onSearch,
	["ytdl:searchMore"] = onSearchMore,
	["ytdl:kind"] = onKind,
	["ytdl:openPlaylist"] = onOpenPlaylist,
	["ytdl:closePlaylist"] = onClosePlaylist,
	["ytdl:toggleTrack"] = onToggleTrack,
	["ytdl:selectAll"] = onSelectAll,
	["ytdl:downloadPlaylist"] = onDownloadPlaylist,
	["ytdl:enqueue"] = onEnqueue,
	["ytdl:cancel"] = onCancel,
	["ytdl:dismiss"] = onDismiss,
	["ytdl:downloadAgain"] = onDownloadAgain,
	["ytdl:clear"] = onClear,
	["ytdl:matchAlbum"] = onMatchAlbum
}

return Downloads
