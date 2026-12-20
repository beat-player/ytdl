local test = require("lde-test")
local fs = require("fs")
local path = require("path")
local paths = require("beat.paths")
local threading = require("threading")
local audio = require("treble.audio")
local worker = require("beat-ytdl.worker")
local downloads = require("beat-ytdl.downloads")

local baseDir = os.tmpname() .. "-ytdl-resume"
local configDir = path.join(baseDir, "config")
local musicRoot = path.join(baseDir, "music")
local oldDirectory = paths.directory
paths.directory = function() return configDir end

---@type beat.ytdl.WorkerJob
local PLAYLIST_JOB = {
	id = 7,
	kind = "playlist",
	input = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
	container = "webm",
	dir = path.join(musicRoot, "YouTube"),
	cacheDir = path.join(configDir, "ytdl-cache"),
	subfolder = "YouTube",
	coverWrite = false,
	cropCover = false,
	playlistInfo = {
		id = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
		title = "Hot Pink",
		channel = "Doja Cat"
	},
	items = {
		{ id = "vid00000001", title = "Track 1", channel = "Doja Cat", duration = 100, index = 1 },
		{ id = "vid00000002", title = "Track 2", channel = "Doja Cat", duration = 100, index = 2 },
		{ id = "vid00000003", title = "Track 3", channel = "Doja Cat", duration = 100, index = 3 },
		{ id = "vid00000004", title = "Track 4", channel = "Doja Cat", duration = 100, index = 4 },
		{ id = "vid00000005", title = "Track 5", channel = "Doja Cat", duration = 100, index = 5 }
	},
	trackCount = 5
}

local albumDir = path.join(PLAYLIST_JOB.dir, "Hot Pink")

---@type table<string, beat.ytdl.YtInfo>
local infos = {}
for at = 1, 5 do
	local id = string.format("vid%08d", at)
	infos[id] = {
		id = id,
		title = "Track " .. tostring(at),
		author = "Doja Cat - Topic",
		channel = "Doja Cat - Topic",
		duration = 100,
		description = "Provided to YouTube by Example\nTrack " .. tostring(at) .. " · Doja Cat\nHot Pink\n",
		uploadDate = "2019-11-07",
		thumbnail = "https://img.example/" .. id .. ".jpg",
		music = { title = "Track " .. tostring(at), artist = "Doja Cat", album = "Hot Pink", year = 2019 },
		client = "test",
		formats = {}
	}
end

---@type string[]
local downloadsSeen = {}

---@return beat.ytdl.YtModule
local function fixtureYt()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 100,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local downloader = {
		info = function(_, input) return infos[input], nil end,
		download = function(_, _, file)
			downloadsSeen[#downloadsSeen + 1] = file
			local data = assert(fs.read("tests/fixtures/tone.opus"))
			assert(fs.write(file, data))
			return true
		end,
		close = function() end
	}
	return {
		new = function() return downloader end,
		bestAudio = function() return format end
	}
end

---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@param hooks beat.ytdl.WorkerHooks?
---@return beat.ytdl.WorkerEvent[]
local function perform(job, yt, hooks)
	local events = {}
	---@param event beat.ytdl.WorkerEvent
	local function send(event) events[#events + 1] = event end
	---@return boolean
	local function notCancelled() return false end
	worker.perform(job, send, notCancelled, yt, fs, hooks)
	return events
end

---@param folder string
---@return string[]
local function audioFiles(folder)
	local names = {}
	local iter = assert(fs.readdir(folder))
	while true do
		local entry = iter()
		if entry == nil then break end
		if entry.type == "file" and entry.name:sub(1, 1) ~= "." then names[#names + 1] = entry.name end
	end
	table.sort(names)
	return names
end

---@param folder string
---@return string[]
local function hiddenFiles(folder)
	local names = {}
	local iter = assert(fs.readdir(folder))
	while true do
		local entry = iter()
		if entry == nil then break end
		if entry.type == "file" and entry.name:sub(1, 1) == "." then names[#names + 1] = entry.name end
	end
	return names
end

---@return beat.ytdl.DownloadsService
local function newService()
	local app = { registry = { hasPlugin = function() return false end } }
	local library = { current = nil }
	local settings = {
		values = { root = musicRoot },
		plugin = function() return { subfolder = "YouTube", autoMatch = false } end
	}
	local toasts = { show = function() end }
	return downloads.new({
		app = app --[[@as beat.App]],
		library = library --[[@as beat.LibraryService]],
		settings = settings --[[@as beat.SettingsService]],
		toasts = toasts --[[@as beat.ToastsService]],
		emit = function() end
	})
end

---@return beat.ytdl.DownloadStatus
local function persistableJob()
	local events = threading.channel()
	local cancel = threading.channel()
	---@type beat.ytdl.CancelMessage
	local cancelMessage = { type = "ytdl:cancel", custom = true, id = 7 }
	---@type beat.ytdl.DismissMessage
	local dismissMessage = { type = "ytdl:dismiss", custom = true, id = 7 }
	---@type beat.ytdl.DownloadAgainMessage
	local againMessage = { type = "ytdl:downloadAgain", custom = true, id = 7 }
	return {
		id = 7,
		kind = "playlist",
		input = PLAYLIST_JOB.input,
		videoId = PLAYLIST_JOB.playlistInfo and PLAYLIST_JOB.playlistInfo.id,
		playlist = true,
		skipped = 0,
		container = "webm",
		status = "downloading",
		statusText = "Downloading",
		label = "Hot Pink",
		title = "Hot Pink",
		artist = "Doja Cat",
		author = "Doja Cat",
		detail = "Opus (.opus)",
		received = 0,
		total = nil,
		cancelRequested = false,
		final = false,
		closed = false,
		dir = PLAYLIST_JOB.dir,
		subfolder = "YouTube",
		cacheDir = assert(PLAYLIST_JOB.cacheDir),
		coverWrite = false,
		cropCover = false,
		playlistInfo = PLAYLIST_JOB.playlistInfo,
		items = PLAYLIST_JOB.items,
		trackCount = 5,
		cancelMessage = cancelMessage,
		dismissMessage = dismissMessage,
		downloadAgainMessage = againMessage,
		events = events,
		cancel = cancel,
		eventAddress = events:address(),
		cancelAddress = cancel:address()
	}
end

test.afterAll(function()
	paths.directory = oldDirectory
	pcall(fs.rmdir, baseDir)
end)

---@return nil
local function resetDirs()
	pcall(fs.rmdir, baseDir)
	fs.mkdirAll(path.join(configDir, "ytdl-cache"))
	fs.mkdirAll(albumDir)
	downloadsSeen = {}
end

test.it("writes every tag and the cover into the hidden temp before the final rename", function()
	resetDirs()
	local events = perform(PLAYLIST_JOB, fixtureYt())
	local last = assert(events[#events])
	test.equal(last.kind, "done")
	local tracks = assert(last.tracks)
	test.equal(#tracks, 5)
	local first = assert(tracks[1])
	test.equal(first.path, path.join(albumDir, "01 - Track 1.opus"))
	test.truthy(downloadsSeen[1] ~= first.path, "the downloader writes the hidden temp name")
	test.equal(downloadsSeen[1], path.join(albumDir, ".01 - Track 1.part.opus"))
	local info = assert(audio.inspect(first.path))
	local tags = assert(info.tags)
	test.equal(tags.title, "Track 1")
	test.equal(tags.artist, "Doja Cat")
	test.equal(tags.album, "Hot Pink")
	test.equal(tags.albumArtist, "Doja Cat")
	test.equal(tags.track, 1)
	test.equal(tags.trackCount, 5)
	test.equal(tags.comment, "https://www.youtube.com/watch?v=vid00000001\nProvided to YouTube by Example")
	local hidden = hiddenFiles(albumDir)
	test.equal(#hidden, 0)
end)

test.it("removes a killed download's temp file, resumes the queued album and finishes every track", function()
	resetDirs()
	local service = newService()
	service.jobs = { persistableJob() }
	service:saveQueue()

	-- Simulate the process dying after track 3's download but before its tags were written.
	local killed = false
	pcall(perform, PLAYLIST_JOB, fixtureYt(), {
		afterDownload = function(file, id)
			if id == "vid00000003" then
				test.equal(fs.exists(file), true)
				killed = true
				error("process killed", 0)
			end
		end
	})
	test.equal(killed, true)
	local before = audioFiles(albumDir)
	test.equal(#before, 2, "only the two complete tracks have final names")
	for _, name in ipairs(before) do
		local info = assert(audio.inspect(path.join(albumDir, name)))
		test.truthy(info.tags ~= nil and info.tags.album == "Hot Pink")
	end
	test.equal(fs.exists(path.join(albumDir, "03 - Track 3.opus")), false)
	local leftover = hiddenFiles(albumDir)
	test.truthy(#leftover >= 1)

	local restarted = newService()
	local restored = assert(restarted.jobs[1])
	test.equal(restored.resumed, true)
	test.equal(restored.status, "queued")
	test.equal(restarted.pendingResume, true)
	test.equal(#downloadsSeen, 3, "the killed run downloaded through track 3")
	test.equal(#hiddenFiles(albumDir), 0, "the restart removed the leftover temp file")

	downloadsSeen = {}
	local events = perform(restored --[[@as beat.ytdl.WorkerJob]], fixtureYt())
	local done = assert(events[#events])
	test.equal(done.kind, "done")
	local tracks = assert(done.tracks)
	test.equal(#tracks, 5)
	test.equal(done.skippedCount, 2, "the two finished tracks were skipped")
	test.equal(#downloadsSeen, 3, "only tracks 3 to 5 downloaded")
	test.equal(downloadsSeen[1], path.join(albumDir, ".03 - Track 3.part.opus"))

	local final = audioFiles(albumDir)
	test.equal(#final, 5)
	for at, name in ipairs(final) do
		local info = assert(audio.inspect(path.join(albumDir, name)))
		local tags = assert(info.tags)
		test.equal(tags.title, "Track " .. tostring(at))
		test.equal(tags.artist, "Doja Cat")
		test.equal(tags.album, "Hot Pink")
		test.equal(tags.albumArtist, "Doja Cat")
		test.equal(tags.track, at)
		test.equal(tags.trackCount, 5)
		test.truthy(tags.comment ~= nil and tags.comment:find("watch?v=vid", 1, true) ~= nil)
	end
	test.equal(#hiddenFiles(albumDir), 0)
end)
