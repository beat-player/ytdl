-- The download queue and its state machine. Jobs are started one at a time on a worker thread,
-- which loads the plugin bundle (and yt's native libraries) in its own Lua state; progress and
-- results come back over a channel, so the UI thread only polls. After a job finishes the folder
-- is added to the library and, once the scanner has put the file there, its tags are written
-- through the metadata service.
local path = require("path")
local threading = require("threading")
local paths = require("beat.paths")
local naming = require("beat-ytdl.naming")
local url = require("beat-ytdl.url")
local byteFormat = require("beat-ytdl.format")

---@class beat.ytdl.TagChanges
---@field title string?
---@field artist string?
---@field album string?

---@class beat.ytdl.EnqueueMessage: beat.MessageFields
---@field type "ytdl:enqueue"
---@field custom true
---@field input string
---@field format "webm"|"m4a"

---@class beat.ytdl.CancelMessage: beat.MessageFields
---@field type "ytdl:cancel"
---@field custom true
---@field id number

---@class beat.ytdl.ClearMessage: beat.MessageFields
---@field type "ytdl:clear"
---@field custom true

---@class beat.ytdl.DownloadStatus
---@field id number
---@field input string
---@field videoId string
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
---@field path string?
---@field dir string
---@field cacheDir string
---@field received number
---@field total number?
---@field cancelRequested boolean
---@field final boolean
---@field metadataSent boolean
---@field closed boolean
---@field trackId number?
---@field tagChanges beat.ytdl.TagChanges?
---@field cancelMessage beat.ytdl.CancelMessage
---@field events threading.Channel
---@field cancel threading.Channel
---@field eventAddress string
---@field cancelAddress string
---@field handle threading.Handle?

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
local FORMAT_NAMES = { webm = "Opus (webm)", m4a = "AAC (m4a)" }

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

---@param job beat.ytdl.DownloadStatus
---@param track beat.Track
---@return boolean
local function tagsApplied(job, track)
	local changes = job.tagChanges
	if changes == nil then return true end
	if changes.title ~= nil and track.title ~= changes.title then return false end
	if changes.artist ~= nil and track.artist ~= changes.artist then return false end
	if changes.album ~= nil and track.album ~= changes.album then return false end
	return true
end

--- Starts one download thread. The closure can only close over `job` (a plain table string.buffer
-- can copy), and the worker has to load the bundle itself: plugin bundles are only in the main
-- state's package.preload, not in a fresh thread's.
---@param job beat.ytdl.DownloadStatus
---@param bundleFile string
---@return threading.Handle
local function spawnJob(job, bundleFile)
	---@type beat.ytdl.WorkerJob
	local threadJob = {
		id = job.id,
		input = job.input,
		container = job.container,
		dir = job.dir,
		cacheDir = job.cacheDir,
		bundleFile = bundleFile,
		eventsAddress = job.eventAddress,
		cancelAddress = job.cancelAddress
	}
	return threading.spawn(function()
		rawset(_G, "LDE_PRELOAD_ONLY", true)
		local ok, err = pcall(dofile, threadJob.bundleFile)
		rawset(_G, "LDE_PRELOAD_ONLY", nil)
		if not ok then return nil, tostring(err) end
		local worker = require("beat-ytdl.worker")
		return worker.work(threadJob)
	end)
end

---@param self beat.ytdl.DownloadsService
---@param job beat.ytdl.DownloadStatus
local function startJob(self, job)
	setStatus(job, "starting")
	local spawned = nil
	local spawnErr = nil
	local ok, err = pcall(function()
		spawned = spawnJob(job, assert(self.bundleFile))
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
		dirty = false
	}, Service)
	Downloads.instance = self
	return self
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
		local container = event.container
		if container == "webm" then
			job.container = "webm"
		elseif container == "m4a" then
			job.container = "m4a"
		end
		job.label = startedLabel(job)
		job.detail = FORMAT_NAMES[job.container]
		if not job.cancelRequested then setStatus(job, "downloading") end
		return true
	elseif event.kind == "progress" then
		if type(event.received) == "number" then job.received = event.received end
		if type(event.total) == "number" then job.total = event.total end
		if job.total ~= nil then
			job.detail = byteFormat.bytes(job.received) .. " of " .. byteFormat.bytes(job.total)
		else
			job.detail = byteFormat.bytes(job.received)
		end
		if not job.cancelRequested then setStatus(job, "downloading") end
		return true
	elseif event.kind == "done" then
		if type(event.path) == "string" then job.path = event.path end
		if type(event.title) == "string" then job.title = event.title end
		if type(event.artist) == "string" then job.artist = event.artist end
		if type(event.author) == "string" then job.author = event.author end
		if type(event.videoTitle) == "string" then job.videoTitle = event.videoTitle end
		local container = event.container
		if container == "webm" then
			job.container = "webm"
		elseif container == "m4a" then
			job.container = "m4a"
		end
		job.label = startedLabel(job)
		job.detail = job.path ~= nil and path.basename(job.path) or nil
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
---@return beat.ytdl.TagChanges
function Service:tagChanges(job)
	local values = self.settings:plugin("ytdl")
	---@type beat.ytdl.TagChanges
	local changes = {}
	if job.title ~= nil and job.title ~= "" then changes.title = job.title end
	if job.artist ~= nil and job.artist ~= "" then changes.artist = job.artist end
	local album = naming.album(values.subfolder, job.author)
	if album ~= "" then changes.album = album end
	return changes
end

--- The scanner finished adding a folder: attach the finished downloads that are now in the library
-- and ask for their tags. Called from the plugin's `libraryChanged` listener.
function Service:libraryChanged()
	local library = self.library.current
	if library == nil then return end
	for _, job in ipairs(self.jobs) do
		local jobPath = job.path
		if job.status == "adding" and not job.metadataSent and jobPath ~= nil then
			local track = findTrack(library, jobPath)
			if track ~= nil then
				job.trackId = track.id
				local changes = self:tagChanges(job)
				job.tagChanges = changes
				if next(changes) == nil or not self.app.registry:hasPlugin("metadata") then
					job.detail = path.basename(jobPath)
					setStatus(job, "done")
				else
					job.metadataSent = true
					setStatus(job, "tagging")
					self.emit({ type = "writeMetadata", trackIds = { track.id }, changes = changes })
				end
			else
				-- The folder add finished and the library still has no track at the path: the
				-- scanner could not read the downloaded container (for example a format the
				-- running beat does not import), so waiting for it would never end.
				local ext = path.extension(jobPath)
				if ext == "webm" then
					fail(job, "WebM Opus files are not supported by beat's library yet; choose AAC (m4a)")
				else
					fail(job, "The downloaded file is not a format the library can read (" .. ext .. ")")
				end
			end
			self.dirty = true
		end
	end
end

---@return boolean changed
function Service:pollTagging()
	local library = self.library.current
	local changed = false
	if library == nil then return false end
	for _, job in ipairs(self.jobs) do
		local jobPath = job.path
		if job.status == "tagging" and jobPath ~= nil then
			-- The metadata service rewrites the file and replaces the library track, so the id
			-- found before writing is no longer the one in the library; look it up by path.
			local track = findTrack(library, jobPath)
			if track ~= nil and tagsApplied(job, track) then
				job.trackId = track.id
				job.detail = path.basename(jobPath)
				setStatus(job, "done")
				changed = true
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
	local cacheDir = path.join(paths.directory(), "ytdl-cache")

	for _, link in ipairs(links) do
		local id = self.nextId
		self.nextId = id + 1
		local events = threading.channel()
		local cancel = threading.channel()
		---@type beat.ytdl.CancelMessage
		local cancelMessage = { type = "ytdl:cancel", custom = true, id = id }
		local eventAddress = events:address()
		local cancelAddress = cancel:address()
		---@type beat.ytdl.DownloadStatus
		local job = {
			id = id,
			input = link.input,
			videoId = link.id,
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
			cacheDir = cacheDir,
			cancelMessage = cancelMessage,
			events = events,
			cancel = cancel,
			eventAddress = eventAddress,
			cancelAddress = cancelAddress
		}
		self.jobs[#self.jobs + 1] = job
	end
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
				return
			elseif job.status == "starting" or job.status == "downloading" then
				job.cancelRequested = true
				job.detail = "Cancelling…"
				setStatus(job, "cancelling")
				job.cancel:push(true)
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
end

---@param _now number
---@return boolean? changed
---@return boolean|number? busy
function Service:step(_now)
	local changed = self.dirty
	self.dirty = false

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
		end
	elseif #self.jobs > 0 then
		self:startNextQueued()
	end

	if self:pollTagging() then changed = true end

	local busy = self.running ~= nil
	if not busy then
		for _, job in ipairs(self.jobs) do
			if job.status == "queued" or job.status == "adding" or job.status == "tagging" then
				busy = true
				break
			end
		end
	end
	if busy then return changed or nil, 0.05 end
	return changed or nil, false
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
		if handle ~= nil then
			job.handle = nil
			if handle:done() then
				pcall(handle.join, handle)
			else
				handle:detach()
			end
		end
		closeChannels(job)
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
local function onClear(self, message)
	if isClear(message) then self:clearFinished() end
end

Downloads.on = {
	["ytdl:enqueue"] = onEnqueue,
	["ytdl:cancel"] = onCancel,
	["ytdl:clear"] = onClear
}

return Downloads
