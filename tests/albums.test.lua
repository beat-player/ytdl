-- The download service end to end, with the network left out: albums and videos go through the
-- service's scheduler, its album preparation, the per-track worker and real files tagged by
-- treble, on a pool whose jobs the test runs by hand. That is what lets a test count how many
-- downloads are in flight, cancel one in the middle of its transfer, or kill the process between
-- two tracks.
local test = require("lde-test")
local fs = require("fs")
local path = require("path")
local paths = require("beat.paths")
local threading = require("threading")
local audio = require("treble.audio")
local worker = require("beat-ytdl.worker")
local downloads = require("beat-ytdl.downloads")

local baseDir = os.tmpname() .. "-ytdl-albums"
local configDir = path.join(baseDir, "config")
local musicRoot = path.join(baseDir, "music")
local downloadDir = path.join(musicRoot, "YouTube")
local oldDirectory = paths.directory
paths.directory = function() return configDir end

local TONE = assert(fs.read("tests/fixtures/tone.opus"))

---@param id string
---@param title string
---@param album string
---@return beat.ytdl.YtInfo
local function trackInfo(id, title, album)
	return {
		id = id,
		title = title,
		author = "Doja Cat - Topic",
		channel = "Doja Cat - Topic",
		duration = 100,
		description = "Provided to YouTube by Example\n" .. title .. " · Doja Cat\n" .. album .. "\n",
		uploadDate = "2019-11-07",
		thumbnail = "https://img.example/" .. id .. ".jpg",
		music = { title = title, artist = "Doja Cat", album = album, year = 2019 },
		client = "test",
		formats = {}
	}
end

---@class AlbumsTest.Failure
---@field message string
---@field kind beat.ytdl.ErrorKind?

---@class AlbumsTest.Entry
---@field job beat.ytdl.WorkerJob
---@field finished boolean
---@field joined boolean
---@field results table

---@class AlbumsTest.World
---@field infos table<string, beat.ytdl.YtInfo>
---@field infoFailures table<string, AlbumsTest.Failure> # Every info call for the id fails
---@field downloadFailures table<string, AlbumsTest.Failure[]> # One failure per download call, then success
---@field onDownload fun(file: string, id: string) # Runs mid-transfer, after the first bytes
---@field downloads string[] # Video ids, one per download call
---@field files string[] # The temp path of each download call
---@field infoCalls string[]
---@field entries AlbumsTest.Entry[]
---@field inflight number
---@field maxInflight number
---@field emitted table[]
---@field clock number
---@field yt beat.ytdl.YtModule

---@type AlbumsTest.World
local world

---@return AlbumsTest.World
local function newWorld()
	local w ---@type AlbumsTest.World
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = #TONE,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local current = nil ---@type string?
	---@type beat.ytdl.Downloader
	local downloader = {
		info = function(_, input)
			-- yt takes a URL or an id; a video job passes the URL it was given.
			input = input:match("[?&]v=([%w_-]+)") or input
			w.infoCalls[#w.infoCalls + 1] = input
			current = input
			local failure = w.infoFailures[input]
			if failure ~= nil then return nil, failure.message, failure.kind end
			return w.infos[input], nil, nil
		end,
		download = function(_, _, file, onProgress)
			local id = assert(current)
			w.downloads[#w.downloads + 1] = id
			w.files[#w.files + 1] = file
			local failures = w.downloadFailures[id]
			if failures ~= nil and #failures > 0 then
				local failure = assert(table.remove(failures, 1))
				return false, failure.message, failure.kind
			end
			assert(fs.write(file, TONE:sub(1, 64)))
			w.onDownload(file, id)
			if onProgress ~= nil then onProgress(64, #TONE) end
			assert(fs.write(file, TONE))
			if onProgress ~= nil then onProgress(#TONE, #TONE) end
			return true, nil, nil
		end,
		close = function() end
	}
	w = {
		onDownload = function() end,
		infos = {},
		infoFailures = {},
		downloadFailures = {},
		downloads = {},
		files = {},
		infoCalls = {},
		entries = {},
		inflight = 0,
		maxInflight = 0,
		emitted = {},
		clock = 0,
		yt = {
			new = function() return downloader end,
			bestAudio = function() return format end
		}
	}
	return w
end

--- A pool of `count` workers whose jobs run when the test says so, the way a threading pool's
--- would: busy until joined, and nil from `run` while every worker is.
---@param count number
---@return beat.ytdl.Pool
local function fakePool(count)
	local busy = 0
	---@type beat.ytdl.Pool
	local pool = {
		run = function(_, job)
			if busy >= count then return nil end
			busy += 1
			---@type AlbumsTest.Entry
			local entry = { job = job, finished = false, joined = false, results = {} }
			world.entries[#world.entries + 1] = entry
			if job.op == "track" or job.op == "download" then
				world.inflight += 1
				if world.inflight > world.maxInflight then world.maxInflight = world.inflight end
			end
			---@type beat.ytdl.Handle
			local handle = {
				done = function() return entry.finished end,
				join = function()
					if not entry.joined then
						entry.joined = true
						busy -= 1
					end
					return unpack(entry.results)
				end
			}
			return handle
		end,
		close = function() end
	}
	return pool
end

--- Runs one worker job to its end, as a pool thread would.
---@param entry AlbumsTest.Entry
local function execute(entry)
	local job = entry.job
	if job.op == "prepare" then
		entry.results = { worker.performAlbumPrepare(job, world.yt, fs) }
	else
		local events = threading.channelFromAddress(assert(job.eventsAddress))
		local cancel = threading.channelFromAddress(assert(job.cancelAddress))
		local requested = false
		---@return boolean
		local function cancelled()
			if not requested and cancel:pop() ~= nil then requested = true end
			return requested
		end
		---@param event beat.ytdl.WorkerEvent
		local function send(event) events:push(event) end
		worker.perform(job, send, cancelled, world.yt, fs)
		events:close()
		cancel:close()
		world.inflight -= 1
	end
	entry.finished = true
end

---@param parallel number
---@param hasBrainz boolean?
---@return beat.ytdl.DownloadsService
local function newService(parallel, hasBrainz)
	local app = { registry = { hasPlugin = function(_, name) return hasBrainz == true and name == "musicbrainz" end } }
	local library = { current = nil }
	local values = { subfolder = "YouTube", autoMatch = true, parallelDownloads = parallel, format = "webm" }
	local settings = {
		values = { root = musicRoot },
		plugin = function() return values end
	}
	local toasts = { show = function() end }
	local service = downloads.new({
		app = app --[[@as beat.App]],
		library = library --[[@as beat.LibraryService]],
		settings = settings --[[@as beat.SettingsService]],
		toasts = toasts --[[@as beat.ToastsService]],
		emit = function(message) world.emitted[#world.emitted + 1] = message end
	})
	service.bundleFile = "beat-ytdl.lua"
	service.poolFactory = function(count) return fakePool(count) end
	service.rateLimitPause = 10
	return service
end

---@param service beat.ytdl.DownloadsService
local function step(service)
	world.clock += 1
	service:step(world.clock)
end

---@return AlbumsTest.Entry?
local function nextEntry()
	for _, entry in ipairs(world.entries) do
		if not entry.finished then return entry end
	end
	return nil
end

---@param service beat.ytdl.DownloadsService
---@return boolean
local function busy(service)
	for _, job in ipairs(service.jobs) do
		local status = job.status
		if status == "queued" or status == "starting" or status == "downloading" or status == "cancelling" then
			return true
		end
	end
	return false
end

--- Steps the service and runs its jobs, oldest first and one at a time, until nothing is left to
--- do or `stop` says so.
---@param service beat.ytdl.DownloadsService
---@param stop (fun(): boolean)?
local function pump(service, stop)
	for _ = 1, 2000 do
		step(service)
		if stop ~= nil and stop() then return end
		local entry = nextEntry()
		if entry ~= nil then
			execute(entry)
		elseif not busy(service) then
			step(service)
			return
		end
	end
	error("the service never settled")
end

--- What a library scan does once the folders are in: the downloaded files become tracks of one
--- album, and the service hears about it.
---@param service beat.ytdl.DownloadsService
local function scan(service)
	local tracks = {}
	for _, job in ipairs(service.jobs) do
		for _, track in ipairs(job.tracks or {}) do
			tracks[#tracks + 1] = { id = #tracks + 1, path = track.path, albumId = 1 }
		end
		if job.path ~= nil then tracks[#tracks + 1] = { id = #tracks + 1, path = job.path, albumId = 2 } end
	end
	local library = {
		tracks = tracks,
		album = function(_, id) return { id = id, title = "Hot Pink", artist = "Doja Cat" } end
	}
	service.library.current = library --[[@as beat.Library]]
	service:libraryChanged()
end

---@param service beat.ytdl.DownloadsService
---@param id string
---@param title string
---@param count number
---@param selected table<number, boolean>?
---@return beat.ytdl.DownloadStatus
local function queueAlbum(service, id, title, count, selected)
	local items = {}
	for at = 1, count do
		local videoId = string.format("%s%04d", (title:gsub("%W", "")):sub(1, 7), at)
		world.infos[videoId] = trackInfo(videoId, "Track " .. tostring(at), title)
		items[at] = { id = videoId, title = "Track " .. tostring(at), channel = "Doja Cat", duration = 100, index = at }
	end
	local chosen = {}
	for at = 1, count do chosen[at] = selected == nil or selected[at] == true end
	service.preview = {
		input = id,
		token = 1,
		started = true,
		loading = false,
		playlist = { id = id, title = title, channel = "Doja Cat", items = items },
		selected = chosen
	}
	service:downloadPlaylist("webm")
	service.preview = nil
	return assert(service.jobs[#service.jobs])
end

---@param service beat.ytdl.DownloadsService
---@param id string
---@param title string
---@return beat.ytdl.DownloadStatus
local function queueVideo(service, id, title)
	world.infos[id] = trackInfo(id, title, title)
	service:enqueue("https://www.youtube.com/watch?v=" .. id, "webm")
	return assert(service.jobs[#service.jobs])
end

---@param folder string
---@return string[] visible
---@return string[] hidden
local function filesIn(folder)
	local visible, hidden = {}, {}
	if not fs.isdir(folder) then return visible, hidden end
	local iter = assert(fs.readdir(folder))
	while true do
		local entry = iter()
		if entry == nil then break end
		if entry.type == "file" then
			if entry.name:sub(1, 1) == "." then
				hidden[#hidden + 1] = entry.name
			else
				visible[#visible + 1] = entry.name
			end
		end
	end
	table.sort(visible)
	return visible, hidden
end

---@param kind string
---@return number
local function emittedCount(kind)
	local count = 0
	for _, message in ipairs(world.emitted) do
		if message.type == kind then count += 1 end
	end
	return count
end

---@param job beat.ytdl.DownloadStatus
---@return number
local function runningTasks(job)
	local count = 0
	for _, task in ipairs(job.tasks or {}) do
		if task.status == "running" or task.handle ~= nil then count += 1 end
	end
	return count
end

local function reset()
	pcall(fs.rmdir, baseDir)
	fs.mkdirAll(path.join(configDir, "ytdl-cache"))
	fs.mkdirAll(downloadDir)
	world = newWorld()
end

test.afterAll(function()
	paths.directory = oldDirectory
	pcall(fs.rmdir, baseDir)
end)

test.it("keeps at most the chosen number of downloads running across two albums and a video", function()
	reset()
	local service = newService(3)
	local first = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 5)
	local second = queueAlbum(service, "OLAK5uyPlanetHer", "Planet Her", 4)
	local single = queueVideo(service, "single00001", "Say So")
	pump(service)
	test.equal(world.maxInflight, 3)
	test.equal(#world.downloads, 10)
	test.equal(first.status, "adding")
	test.equal(second.status, "adding")
	test.equal(single.error, nil)
	test.equal(single.status, "adding")

	for _, case in ipairs({ { job = first, album = "Hot Pink", count = 5 }, { job = second, album = "Planet Her", count = 4 } }) do
		local folder = path.join(downloadDir, case.album)
		local names = filesIn(folder)
		test.equal(#names, case.count)
		for at, name in ipairs(names) do
			test.equal(name, string.format("%02d - Track %d.opus", at, at))
			local tags = assert(assert(audio.inspect(path.join(folder, name))).tags)
			test.equal(tags.title, "Track " .. tostring(at))
			test.equal(tags.album, case.album)
			test.equal(tags.albumArtist, "Doja Cat")
			test.equal(tags.track, at)
			test.equal(tags.trackCount, case.count)
		end
		local _, hidden = filesIn(folder)
		test.equal(#hidden, 0)
		test.equal(case.job.detail, tostring(case.count) .. " tracks")
	end
	-- Every file was written under its hidden temp name and renamed once tagged.
	for _, file in ipairs(world.files) do
		test.equal(path.basename(file):sub(1, 1), ".")
	end
end)

test.it("adds the album once its last track settles and sends the MusicBrainz match once", function()
	reset()
	local service = newService(3, true)
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 5)
	local doneWhenAdded = nil
	pump(service, function()
		if doneWhenAdded == nil and emittedCount("libraryAddFolder") > 0 then doneWhenAdded = job.doneCount end
		return false
	end)
	test.equal(doneWhenAdded, 5)
	test.equal(emittedCount("libraryAddFolder"), 1)
	test.equal(emittedCount("musicbrainz:matchAlbum"), 0)
	scan(service)
	test.equal(job.status, "done")
	test.equal(emittedCount("musicbrainz:matchAlbum"), 1)
	scan(service)
	pump(service)
	test.equal(emittedCount("musicbrainz:matchAlbum"), 1)
end)

test.it("cancels every running and queued track of an album and leaves no partial file", function()
	reset()
	local service = newService(3)
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 8)
	world.onDownload = function(_, id)
		if id == "HotPink0003" then service:cancelJob(job.id) end
	end
	pump(service)
	test.equal(job.status, "cancelled")
	test.equal(runningTasks(job), 0)
	test.equal(service.activeTracks, 0)
	test.equal(nextEntry(), nil)
	test.equal(#world.downloads, 3, "the tracks queued behind the cancel never started")
	local folder = path.join(downloadDir, "Hot Pink")
	local names, hidden = filesIn(folder)
	test.equal(#hidden, 0, "no temp file is left in the album folder")
	test.equal(#names, 2, "the two tracks finished before the cancel stay")
	local _, partials = filesIn(path.join(configDir, "ytdl-cache", "partial"))
	test.equal(#partials, 0)
end)

test.it("finishes an album around a track that fails twice and downloads only that one again", function()
	reset()
	local service = newService(3, true)
	world.downloadFailures["HotPink0003"] = {
		{ message = "download failed after trying visionos: visionos: HTTP 503 from https://example.invalid", kind = "http" },
		{ message = "download failed after trying visionos: visionos: HTTP 503 from https://example.invalid", kind = "http" }
	}
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 5)
	pump(service)
	test.equal(job.status, "adding")
	test.equal(#world.downloads, 6, "five tracks and one automatic second try")
	test.equal(world.downloads[6], "HotPink0003")
	local problems = assert(job.problems)
	test.equal(#problems, 1)
	local problem = assert(problems[1])
	test.equal(problem.kind, "failed")
	test.equal(problem.title, "Track 3")
	test.equal(problem.reason, "HTTP 503")
	test.equal(job.detail, "4 of 5 downloaded")
	test.equal(service.rateLimited, false)
	scan(service)
	test.equal(job.status, "done")
	test.equal(job.detail, "Doja Cat · 4 of 5 downloaded")
	test.equal(emittedCount("musicbrainz:matchAlbum"), 1, "the tracks that did download are matched")
	test.equal(service:canDownloadAgain(job), true)

	world.downloads = {}
	service:downloadAgain(job.id)
	pump(service)
	test.equal(#world.downloads, 1)
	test.equal(world.downloads[1], "HotPink0003")
	test.equal(job.problems, nil)
	test.equal(#filesIn(path.join(downloadDir, "Hot Pink")), 5)
end)

test.it("skips an age-restricted track without retrying it or slowing down", function()
	reset()
	local service = newService(3)
	world.infoFailures["HotPink0002"] = {
		message = "visionos: LOGIN_REQUIRED: Sign in to confirm your age; tv_samsung: LOGIN_REQUIRED: Sign in to confirm your age",
		kind = "age_restricted"
	}
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 4)
	pump(service)
	test.equal(job.status, "adding")
	local asked = 0
	for _, id in ipairs(world.infoCalls) do
		if id == "HotPink0002" then asked += 1 end
	end
	test.equal(asked, 1)
	test.equal(service.rateLimited, false)
	local problems = assert(job.problems)
	test.equal(#problems, 1)
	local problem = assert(problems[1])
	test.equal(problem.kind, "skipped")
	test.equal(problem.title, "Track 2")
	test.equal(problem.reason, "age-restricted")
	test.equal(job.detail, "3 of 4 downloaded")
	scan(service)
	test.equal(service:canDownloadAgain(job), false)
end)

test.it("drops to one download at a time after a 429 and retries that track", function()
	reset()
	local service = newService(3)
	world.downloadFailures["HotPink0002"] = {
		{ message = "download failed after trying visionos: visionos: HTTP 429 from https://example.invalid", kind = "http" }
	}
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 6)
	local inflightAfter = 0
	pump(service, function()
		if service.rateLimited and world.inflight > inflightAfter then inflightAfter = world.inflight end
		return false
	end)
	test.equal(service.rateLimited, true)
	test.equal(job.status, "adding")
	test.equal(job.problems, nil)
	test.equal(#world.downloads, 7)
	local retried = 0
	for _, id in ipairs(world.downloads) do
		if id == "HotPink0002" then retried += 1 end
	end
	test.equal(retried, 2)
	-- The downloads already running when the 429 came finish; nothing new starts beside them.
	local entriesAfter = 0
	for _, entry in ipairs(world.entries) do
		if entry.job.op == "track" and entry.job.item ~= nil and entry.job.item.id == "HotPink0002" then entriesAfter += 1 end
	end
	test.equal(entriesAfter, 2)
	test.truthy(inflightAfter <= 3)
	local second = queueAlbum(service, "OLAK5uyPlanetHer", "Planet Her", 3)
	world.maxInflight = 0
	pump(service)
	test.equal(second.status, "adding")
	test.equal(world.maxInflight, 1)
end)

test.it("resumes an album after a crash and downloads only the tracks not on disk", function()
	reset()
	local service = newService(1)
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 5)
	-- Two tracks finish, then the process dies with the third half written.
	pump(service, function() return (job.doneCount or 0) >= 2 end)
	local folder = path.join(downloadDir, "Hot Pink")
	assert(fs.write(path.join(folder, ".03 - Track 3.HotPink0003.part.opus"), TONE:sub(1, 64)))
	local before, leftovers = filesIn(folder)
	test.equal(#before, 2)
	test.equal(#leftovers, 1)

	world.entries = {}
	world.downloads = {}
	local restarted = newService(3)
	local restored = assert(restarted.jobs[1])
	test.equal(restored.resumed, true)
	test.equal(restored.status, "queued")
	local _, cleaned = filesIn(folder)
	test.equal(#cleaned, 0, "the restart removed the leftover temp file")
	pump(restarted)
	test.equal(restored.status, "adding")
	test.equal(#world.downloads, 3)
	test.equal(world.downloads[1], "HotPink0003")
	test.equal(restored.skipped, 2)
	local names = filesIn(folder)
	test.equal(#names, 5)
	for at, name in ipairs(names) do
		local tags = assert(assert(audio.inspect(path.join(folder, name))).tags)
		test.equal(tags.track, at)
		test.equal(tags.trackCount, 5)
		test.equal(tags.album, "Hot Pink")
	end
end)

test.it("downloads an album only once and only a track whose file was deleted after that", function()
	reset()
	local service = newService(3)
	local job = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 3)
	pump(service)
	scan(service)
	test.equal(#world.downloads, 3)

	local again = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 3)
	pump(service)
	test.equal(#world.downloads, 3, "a second download of the album fetches nothing")
	test.equal(again.skipped, 3)

	local folder = path.join(downloadDir, "Hot Pink")
	assert(fs.delete(path.join(folder, "02 - Track 2.opus")))
	scan(service)
	test.equal(service:canDownloadAgain(job), true)
	service:downloadAgain(job.id)
	pump(service)
	test.equal(#world.downloads, 4)
	test.equal(world.downloads[4], "HotPink0002")
	test.equal(#filesIn(folder), 3)
end)

test.it("downloads only the ticked preview rows and never ticks a row that cannot play", function()
	reset()
	local service = newService(3)
	---@type beat.ytdl.PlaylistItem[]
	local items = {}
	for at = 1, 4 do
		items[at] = {
			id = string.format("preview%04d", at),
			title = "Track " .. tostring(at),
			channel = "Doja Cat",
			index = at,
			-- The playlist page itself marks a removed video.
			errorKind = at == 4 and "unavailable" or nil
		}
	end
	service.availability["preview0002"] = "age_restricted"
	service:queueProbes(items)
	test.equal(#service.probeQueue, 2)
	service.preview = {
		input = "PLpreview",
		token = 1,
		started = true,
		loading = false,
		playlist = { id = "PLpreview", title = "Mixed", channel = "Doja Cat", items = items },
		selected = { true, true, true, true }
	}
	service:deselectUnplayable()
	test.equal(service.preview.selected[2], false)
	test.equal(service.preview.selected[4], false)
	test.equal(service:unplayable("preview0002"), "age_restricted")
	test.equal(service:unplayable("preview0004"), "unavailable")
	service:toggleTrack(2)
	service:selectAll(true)
	test.equal(service.preview.selected[2], false)
	test.equal(service.preview.selected[1], true)
	service:downloadPlaylist("webm")
	local job = assert(service.jobs[1])
	local ids = {}
	for _, item in ipairs(job.items or {}) do ids[#ids + 1] = item.id end
	test.equal(table.concat(ids, ","), "preview0001,preview0003")
end)

test.it("shows a download as queued, then downloading, then downloaded, until its card goes", function()
	reset()
	local service = newService(1)
	test.equal(service:downloadState("single00001", "video"), nil)
	local first = queueVideo(service, "single00001", "Say So")
	local second = queueVideo(service, "single00002", "Juicy")
	test.equal(service:downloadState("single00001", "video"), "queued")
	step(service)
	test.equal(service:downloadState("single00001", "video"), "active")
	test.equal(service:downloadState("single00002", "video"), "queued")
	service:cancelJob(second.id)
	test.equal(service:downloadState("single00002", "video"), nil)
	pump(service)
	scan(service)
	test.equal(first.status, "done")
	test.equal(service:downloadState("single00001", "video"), "done")
	service:dismissJob(first.id)
	test.equal(service:downloadState("single00001", "video"), nil)

	world.infoFailures["single00003"] = { message = "visionos: ERROR: This video is unavailable", kind = "unavailable" }
	local failed = queueVideo(service, "single00003", "Gone")
	pump(service)
	test.equal(failed.status, "error")
	test.equal(service:downloadState("single00003", "video"), nil)

	local album = queueAlbum(service, "OLAK5uyHotPink", "Hot Pink", 2)
	test.equal(service:downloadState("OLAK5uyHotPink", "playlist"), "queued")
	step(service)
	test.equal(service:downloadState("OLAK5uyHotPink", "playlist"), "active")
	pump(service)
	scan(service)
	test.equal(album.status, "done")
	test.equal(service:downloadState("OLAK5uyHotPink", "playlist"), "done")
end)
