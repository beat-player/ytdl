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

---@class beat.ytdl.ClearMessage: beat.MessageFields
---@field type "ytdl:clear"
---@field custom true

---@class beat.ytdl.SearchState
---@field query string
---@field kind "video"|"playlist"
---@field items beat.ytdl.YtSearchItem[]
---@field continuation string?
---@field loading boolean
---@field error string?
---@field token number
---@field handle threading.Handle?
---@field pending boolean
---@field pendingAt number?
---@field requestQuery string?
---@field append boolean

---@class beat.ytdl.PreviewState
---@field input string
---@field token number
---@field handle threading.Handle?
---@field loading boolean
---@field error string?
---@field playlist beat.ytdl.Playlist?
---@field selected table<number, boolean>

---@class beat.ytdl.ThumbEntry
---@field key string
---@field url string
---@field path string
---@field state "loading"|"done"|"failed"

---@class beat.ytdl.TaggedTrack
---@field path string
---@field changes treble.TagChanges
---@field title string?
---@field artist string?
---@field trackId number?

---@class beat.ytdl.DownloadStatus
---@field id number
---@field kind "video"|"playlist"
---@field input string
---@field videoId string?
---@field playlist boolean
---@field container "webm"|"m4a"
---@field status "queued"|"starting"|"downloading"|"adding"|"tagging"|"done"|"error"|"cancelled"|"cancelling"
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
---@field taggedTracks beat.ytdl.TaggedTrack[]?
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
---@field metadataSent boolean
---@field closed boolean
---@field trackId number?
---@field albumId number?
---@field albumTitle string?
---@field albumArtist string?
---@field tagChanges treble.TagChanges?
---@field cancelMessage beat.ytdl.CancelMessage
---@field dismissMessage beat.ytdl.DismissMessage
---@field events threading.Channel
---@field cancel threading.Channel
---@field eventAddress string
---@field cancelAddress string
---@field handle threading.Handle?

-- Jobs whose worker was still alive when the service shut down. Their channels must outlive the
-- worker's attach, so they are kept until the process ends rather than finalized by the collector.
---@type beat.ytdl.DownloadStatus[]
local abandonedJobs = {}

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
---@field cacheDir string
---@field thumbDir string
---@field search beat.ytdl.SearchState
---@field preview beat.ytdl.PreviewState?
---@field previewToken number
---@field retired threading.Handle[]
---@field thumbs table<string, beat.ytdl.ThumbEntry>
---@field thumbQueue { key: string, url: string, path: string }[]
---@field thumbInflight { key: string, url: string, path: string }[]?
---@field thumbHandle threading.Handle?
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
	tagging = "Writing tags…",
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

---@param job beat.ytdl.DownloadStatus
---@param message string
local function fail(job, message)
	job.error = message
	job.detail = message
	job.final = true
	setStatus(job, "error")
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

---@param changes treble.TagChanges?
---@param track beat.Track
---@return boolean
local function tagsApplied(changes, track)
	if changes == nil then return true end
	if type(changes.title) == "string" and track.title ~= changes.title then return false end
	if type(changes.artist) == "string" and track.artist ~= changes.artist then return false end
	if type(changes.album) == "string" and track.album ~= changes.album then return false end
	if type(changes.albumArtist) == "string" and track.albumArtist ~= changes.albumArtist then return false end
	if type(changes.track) == "number" and track.number ~= changes.track then return false end
	return true
end

---@param self beat.ytdl.DownloadsService
---@param job table
---@return threading.Handle?
---@return string?
local function spawnThread(self, job)
	local bundleFile = self.bundleFile
	if bundleFile == nil or bundleFile == "" then return nil, "The plugin was not loaded from a bundle file" end
	local ok, result = pcall(threading.spawn, function()
		rawset(_G, "LDE_PRELOAD_ONLY", true)
		local loaded, err = pcall(dofile, bundleFile)
		rawset(_G, "LDE_PRELOAD_ONLY", nil)
		if not loaded then return nil, tostring(err) end
		local worker = require("beat-ytdl.worker")
		return worker.run(job)
	end)
	if ok then return result end
	return nil, tostring(result)
end

--- Starts one download thread. The closure can only close over `job` (a plain table string.buffer
--- can copy), and the worker has to load the bundle itself: plugin bundles are only in the main
--- state's package.preload, not in a fresh thread's.
---@param job beat.ytdl.DownloadStatus
---@param bundleFile string
---@return threading.Handle?
---@return string?
local function spawnJob(job, bundleFile)
	---@type beat.ytdl.WorkerJob
	local threadJob = {
		op = "download",
		id = job.id,
		kind = job.kind,
		input = job.input,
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
	local ok, result = pcall(threading.spawn, function()
		rawset(_G, "LDE_PRELOAD_ONLY", true)
		local loaded, err = pcall(dofile, bundleFile)
		rawset(_G, "LDE_PRELOAD_ONLY", nil)
		if not loaded then return nil, tostring(err) end
		local worker = require("beat-ytdl.worker")
		return worker.run(threadJob)
	end)
	if ok then return result end
	return nil, tostring(result)
end

---@param self beat.ytdl.DownloadsService
---@param job beat.ytdl.DownloadStatus
local function startJob(self, job)
	setStatus(job, "starting")
	local spawned, spawnErr
	local ok, err = pcall(function()
		spawned, spawnErr = spawnJob(job, assert(self.bundleFile))
	end)
	if not ok then spawnErr = tostring(err) end
	if spawned == nil then
		fail(job, spawnErr or "could not start the download thread")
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
		retired = {},
		thumbs = {},
		thumbQueue = {},
		thumbInflight = nil,
		thumbHandle = nil
	}, Service)
	Downloads.instance = self
	return self
end

---@param handle threading.Handle
function Service:retire(handle)
	self.retired[#self.retired + 1] = handle
end

function Service:reapRetired()
	local retired = self.retired
	for at = #retired, 1, -1 do
		local handle = retired[at]
		if handle ~= nil and handle:done() then
			pcall(handle.join, handle)
			table.remove(retired, at)
		end
	end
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

---@param query string
---@param kind "video"|"playlist"
---@param continuation string?
---@param append boolean
function Service:beginSearch(query, kind, continuation, append)
	local s = self.search
	local clean = searchRules.cleanQuery(query)
	s.token = s.token + 1
	if s.handle ~= nil then
		self:retire(s.handle)
		s.handle = nil
	end
	s.kind = kind
	s.requestQuery = query
	s.append = append == true
	s.loading = clean ~= ""
	s.error = nil
	if not append then
		s.items = {}
		s.continuation = nil
	end
	self.dirty = true
	if clean == "" then return end

	local workerQuery = kind == "playlist" and searchRules.albumQuery(query) or clean
	local handle, err = spawnThread(self, {
		op = "search",
		query = workerQuery,
		kind = kind,
		limit = SEARCH_LIMIT,
		continuation = continuation,
		cacheDir = self.cacheDir
	})
	if handle == nil then
		s.loading = false
		s.error = err or "Could not start the search"
		self.dirty = true
		return
	end
	s.handle = handle
end

---@param input string
function Service:openPlaylist(input)
	local text = meta.trim(input)
	local previous = self.preview
	if previous ~= nil and previous.handle ~= nil then self:retire(previous.handle) end
	self.previewToken = self.previewToken + 1
	---@type beat.ytdl.PreviewState
	local preview = {
		input = text,
		token = self.previewToken,
		handle = nil,
		loading = true,
		error = nil,
		playlist = nil,
		selected = {}
	}
	self.preview = preview
	local handle, err = spawnThread(self, { op = "playlist", input = text, cacheDir = self.cacheDir })
	if handle == nil then
		preview.loading = false
		preview.error = err or "Could not load the playlist"
	else
		preview.handle = handle
	end
	self.dirty = true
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
		if type(event.changes) == "table" then job.tagChanges = event.changes end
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
		if type(event.changes) == "table" then job.tagChanges = event.changes end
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
		fail(job, type(event.message) == "string" and event.message or "The download failed")
		return true
	elseif event.kind == "cancelled" then
		job.detail = "Cancelled"
		job.final = true
		job.cancelRequested = false
		setStatus(job, "cancelled")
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
---@return treble.TagChanges
function Service:tagChanges(job)
	local values = self.settings:plugin("ytdl")
	---@type treble.TagChanges
	local changes = {}
	if job.title ~= nil and job.title ~= "" then changes.title = job.title end
	if job.artist ~= nil and job.artist ~= "" then changes.artist = job.artist end
	local album = naming.album(values.subfolder, job.author)
	if album ~= "" then changes.album = album end
	return changes
end

---@param job beat.ytdl.DownloadStatus
---@param library beat.Library
---@param track beat.Track?
local function finishJob(job, library, track)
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
		if job.artist ~= nil and job.artist ~= "" then text = job.artist .. " · " .. text end
		job.detail = text
	else
		job.detail = job.path ~= nil and path.basename(job.path) or job.detail
	end
	job.final = true
	setStatus(job, "done")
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

---@param job beat.ytdl.DownloadStatus
---@param library beat.Library
function Service:finishTagged(job, library)
	local track = nil
	if job.playlist then
		local entries = job.taggedTracks or {}
		for _, entry in ipairs(entries) do
			local found = findTrack(library, entry.path)
			if found ~= nil then
				track = found
				break
			end
		end
	else
		local jobPath = job.path
		if jobPath ~= nil then track = findTrack(library, jobPath) end
	end
	finishJob(job, library, track)
	if job.playlist and job.albumId ~= nil then
		local values = self.settings:plugin("ytdl")
		if values.autoMatch ~= false and self.app.registry:hasPlugin("musicbrainz") then
			self:emitMatch(job.albumId, true)
		end
	end
	self.dirty = true
end

--- The scanner finished adding a folder: attach the finished downloads that are now in the library
-- and ask for their tags. Called from the plugin's `libraryChanged` listener.
function Service:libraryChanged()
	local library = self.library.current
	if library == nil then return end
	local hasMetadata = self.app.registry:hasPlugin("metadata")
	for _, job in ipairs(self.jobs) do
		if job.status == "adding" and not job.metadataSent then
			if job.playlist then
				local downloads = job.tracks or {}
				local pending = {}
				local missing = nil
				local firstTrack = nil
				for _, item in ipairs(downloads) do
					local track = findTrack(library, item.path)
					if track == nil then
						missing = item.path
						break
					end
					if firstTrack == nil then firstTrack = track end
					pending[#pending + 1] = {
						path = item.path,
						changes = item.changes,
						title = item.title,
						artist = item.artist,
						trackId = track.id
					}
				end
				if missing ~= nil then
					local ext = path.extension(missing)
					fail(job, "The downloaded file is not a format the library can read (" .. tostring(ext) .. ")")
				elseif #pending == 0 then
					fail(job, "The playlist downloaded no tracks")
				else
					job.taggedTracks = pending
					job.metadataSent = true
					local anyChanges = false
					for _, entry in ipairs(pending) do
						if entry.changes ~= nil and next(entry.changes) ~= nil then
							anyChanges = true
							break
						end
					end
					if not anyChanges or not hasMetadata then
						finishJob(job, library, firstTrack)
						if job.playlist and job.albumId ~= nil then
							local values = self.settings:plugin("ytdl")
							if values.autoMatch ~= false and self.app.registry:hasPlugin("musicbrainz") then
								self:emitMatch(job.albumId, true)
							end
						end
					else
						setStatus(job, "tagging")
						for _, entry in ipairs(pending) do
							if entry.changes ~= nil and next(entry.changes) ~= nil then
								self.emit({
									type = "writeMetadata",
									trackIds = { entry.trackId },
									changes = entry.changes
								})
							end
						end
					end
				end
			else
				local jobPath = job.path
				if jobPath ~= nil then
					local track = findTrack(library, jobPath)
					if track ~= nil then
						job.trackId = track.id
						local changes = job.tagChanges or self:tagChanges(job)
						job.tagChanges = changes
						if next(changes) == nil or not hasMetadata then
							finishJob(job, library, track)
						else
							job.metadataSent = true
							setStatus(job, "tagging")
							self.emit({ type = "writeMetadata", trackIds = { track.id }, changes = changes })
						end
					else
						local ext = path.extension(jobPath)
						fail(job, "The downloaded file is not a format the library can read (" .. tostring(ext) .. ")")
					end
				end
			end
			self.dirty = true
		end
	end
end

---@return boolean changed
function Service:pollTagging()
	local library = self.library.current
	if library == nil then return false end
	local changed = false
	for _, job in ipairs(self.jobs) do
		if job.status == "tagging" then
			if job.playlist then
				local entries = job.taggedTracks or {}
				local allDone = true
				for _, entry in ipairs(entries) do
					local track = findTrack(library, entry.path)
					if track ~= nil and tagsApplied(entry.changes, track) then
						entry.trackId = track.id
					else
						allDone = false
					end
				end
				if allDone and #entries > 0 then
					self:finishTagged(job, library)
					changed = true
				end
			else
				local jobPath = job.path
				if jobPath ~= nil then
					-- The metadata service rewrites the file and replaces the library track, so the
					-- id found before writing is no longer the one in the library; look it up by path.
					local track = findTrack(library, jobPath)
					if track ~= nil and tagsApplied(job.tagChanges, track) then
						job.trackId = track.id
						self:finishTagged(job, library)
						changed = true
					end
				end
			end
		end
	end
	return changed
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
		---@type beat.ytdl.DownloadStatus
		local job = {
			id = id,
			kind = "video",
			input = link.input,
			videoId = link.id,
			playlist = false,
			container = container,
			status = "queued",
			statusText = "Queued",
			label = link.input,
			detail = FORMAT_NAMES[container],
			received = 0,
			total = nil,
			cancelRequested = false,
			final = false,
			metadataSent = false,
			closed = false,
			dir = dir,
			subfolder = subfolder,
			cacheDir = self.cacheDir,
			coverWrite = coverWrite,
			cropCover = cropCover,
			cancelMessage = cancelMessage,
			dismissMessage = dismissMessage,
			events = events,
			cancel = cancel,
			eventAddress = events:address(),
			cancelAddress = cancel:address()
		}
		self.jobs[#self.jobs + 1] = job
	end
	self.dirty = true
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
		metadataSent = false,
		closed = false,
		dir = dir,
		subfolder = subfolder,
		cacheDir = self.cacheDir,
		coverWrite = coverWrite,
		cropCover = cropCover,
		cancelMessage = cancelMessage,
		dismissMessage = dismissMessage,
		events = events,
		cancel = cancel,
		eventAddress = events:address(),
		cancelAddress = cancel:address()
	}
	self.jobs[#self.jobs + 1] = job
	self.dirty = true
	self:startNextQueued()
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
				return
			elseif job.status == "starting" or job.status == "downloading" then
				job.cancelRequested = true
				job.detail = "Cancelling…"
				setStatus(job, "cancelling")
				job.cancel:push(true)
				self.dirty = true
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

	self:reapRetired()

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
			local ok, result, err = pcall(handle.join, handle)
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
			soon(0.05)
		end
	end

	-- Playlist preview: the latest open-playlist lookup.
	local preview = self.preview
	if preview ~= nil and preview.handle ~= nil then
		local handle = preview.handle
		if handle:done() then
			preview.handle = nil
			local ok, result, err = pcall(handle.join, handle)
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
			soon(0.05)
		end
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
		local handle, err = spawnThread(self, {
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
					fail(running, tostring(result))
				elseif type(workerErr) == "string" and workerErr ~= "" then
					fail(running, workerErr)
				elseif type(result) == "string" and result ~= "" then
					fail(running, result)
				else
					fail(running, "The download ended without a result")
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

	if self:pollTagging() then changed = true end
	if self.dirty then
		changed = true
		self.dirty = false
	end

	local active = self.running ~= nil
	if not active then
		for _, job in ipairs(self.jobs) do
			if job.status == "queued" or job.status == "adding" or job.status == "tagging" then
				active = true
				break
			end
		end
	end
	if search.loading or search.pending or search.handle ~= nil then active = true end
	if preview ~= nil and (preview.loading or preview.handle ~= nil) then active = true end
	if self.thumbHandle ~= nil or #self.thumbQueue > 0 then active = true end
	if active then soon(0.05) end
	if wait == nil then return changed or nil, false end
	return changed or nil, wait
end

--- Cancels and lets go of every thread without waiting for a stalled network transfer: the
-- process may be closing and a 60-second curl timeout is not something shutdown can wait out.
function Service:shutdown()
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
				pcall(handle.detach, handle)
				live = true
			end
		end
		if live then
			-- A detached worker may not have attached its channel references yet; closing the
			-- creator's side now would free them under it. Keep the job (and its channels) for the
			-- rest of the process, as a detached job is kept; the worker closes its own references.
			abandonedJobs[#abandonedJobs + 1] = job
		else
			closeChannels(job)
		end
	end
	for _, handle in ipairs(self.retired) do
		if handle:done() then pcall(handle.join, handle) else pcall(handle.detach, handle) end
	end
	self.retired = {}
	if self.search.handle ~= nil then
		local handle = self.search.handle
		self.search.handle = nil
		if handle:done() then pcall(handle.join, handle) else pcall(handle.detach, handle) end
	end
	if self.preview ~= nil and self.preview.handle ~= nil then
		local handle = self.preview.handle
		self.preview.handle = nil
		if handle:done() then pcall(handle.join, handle) else pcall(handle.detach, handle) end
	end
	if self.thumbHandle ~= nil then
		local handle = self.thumbHandle
		self.thumbHandle = nil
		if handle:done() then pcall(handle.join, handle) else pcall(handle.detach, handle) end
	end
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
		if s.handle ~= nil then
			self:retire(s.handle)
			s.handle = nil
		end
		s.loading = false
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
		if s.handle ~= nil then
			self:retire(s.handle)
			s.handle = nil
		end
		s.loading = false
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
		s.items = {}
		s.continuation = nil
		s.loading = false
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
	local preview = self.preview
	if preview ~= nil and preview.handle ~= nil then
		self:retire(preview.handle)
		preview.handle = nil
	end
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
	["ytdl:clear"] = onClear,
	["ytdl:matchAlbum"] = onMatchAlbum
}

return Downloads
