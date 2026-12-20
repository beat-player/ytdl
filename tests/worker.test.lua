local test = require("lde-test")
local worker = require("beat-ytdl.worker")

---@type beat.ytdl.WorkerHooks
local HOOKS = {
	writeTags = function() return true end
}

---@param job beat.ytdl.WorkerJob
---@param yt beat.ytdl.YtModule
---@param fs beat.ytdl.FsModule
---@return beat.ytdl.WorkerEvent[]
local function collect(job, yt, fs)
	local events = {}
	---@param event beat.ytdl.WorkerEvent
	local function send(event)
		events[#events + 1] = event
	end
	---@return boolean
	local function notCancelled() return false end
	worker.perform(job, send, notCancelled, yt, fs, HOOKS)
	return events
end

---@return { fs: beat.ytdl.FsModule, made: table<string, boolean>, deleted: string[], files: table<string, boolean> }
local function fakeFs()
	local made = {}
	local deleted = {}
	local files = {}
	---@type beat.ytdl.FsModule
	local fs = {
		mkdirAll = function(dir)
			made[dir] = true
			return true
		end,
		exists = function(p) return files[p] == true end,
		delete = function(p)
			deleted[#deleted + 1] = p
			files[p] = nil
			return true
		end,
		move = function(from, to)
			files[from] = nil
			files[to] = true
			return true
		end
	}
	return { fs = fs, made = made, deleted = deleted, files = files }
end

---@class WorkerTest.State
---@field cacheDir string?
---@field closed boolean
---@field container string?
---@field input string?
---@field format beat.ytdl.YtFormat?
---@field downloaded string?

---@param info beat.ytdl.YtInfo?
---@param infoErr string?
---@param download fun(format: beat.ytdl.YtFormat, path: string, onProgress: fun(received: number, total: number?)?): boolean, string?
---@param format beat.ytdl.YtFormat?
---@return { yt: beat.ytdl.YtModule, state: WorkerTest.State }
local function fakeYt(info, infoErr, download, format)
	---@type WorkerTest.State
	local state = { cacheDir = nil, closed = false, container = nil, input = nil, format = nil, downloaded = nil }
	local downloader = {
		info = function(_, input)
			state.input = input
			return info, infoErr
		end,
		download = function(_, givenFormat, path, onProgress)
			state.downloaded = path
			state.format = givenFormat
			return download(givenFormat, path, onProgress)
		end,
		close = function()
			state.closed = true
		end
	}
	---@type beat.ytdl.YtModule
	local yt = {
		new = function(opts)
			state.cacheDir = opts.cacheDir
			return downloader
		end,
		bestAudio = function(givenInfo, container)
			state.container = container
			return format
		end
	}
	return { yt = yt, state = state }
end

---@type beat.ytdl.WorkerJob
local JOB = {
	id = 3,
	input = "https://youtu.be/jNQXAC9IVRw",
	container = "webm",
	dir = "/music/YouTube",
	cacheDir = "/config/ytdl-cache",
	bundleFile = "/plugins/beat-ytdl.lua",
	eventsAddress = "events",
	cancelAddress = "cancel"
}

---@return beat.ytdl.YtInfo
local function info(title, author)
	return {
		id = "jNQXAC9IVRw",
		title = title,
		author = author,
		duration = 19,
		client = "visionos",
		formats = {}
	}
end

test.it("downloads into the subfolder and reports the split title and file name", function()
	local fs = fakeFs()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 10,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local fake = fakeYt(info("Daft Punk - Around the World", "Daft Punk"), nil, function(_, path, onProgress)
		assert(onProgress ~= nil)
		onProgress(5, 10)
		onProgress(10, 10)
		return true
	end, format)

	local events = collect(JOB, fake.yt, fs.fs)
	test.equal(fake.state.cacheDir, "/config/ytdl-cache")
	test.equal(fake.state.container, "webm")
	test.equal(fake.state.input, JOB.input)
	test.equal(fake.state.closed, true)
	test.equal(fs.made["/music/YouTube"], true)

	local kinds = {}
	for _, event in ipairs(events) do kinds[#kinds + 1] = event.kind end
	test.equal(table.concat(kinds, ","), "started,progress,progress,done")

	local done = assert(events[#events])
	test.equal(done.title, "Around the World")
	test.equal(done.artist, "Daft Punk")
	test.equal(done.author, "Daft Punk")
	test.equal(done.videoId, "jNQXAC9IVRw")
	test.equal(done.path, "/music/YouTube/Daft Punk - Around the World.opus")
	test.equal(done.container, "webm")
end)

test.it("falls back to the channel and the video id when the title has no artist split", function()
	local fs = fakeFs()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 140,
		mimeType = "audio/mp4",
		container = "m4a",
		codec = "mp4a.40.2",
		bitrate = 128000,
		size = nil,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local fake = fakeYt(info("Me at the zoo", "jawed"), nil, function(_, _, onProgress)
		if onProgress then onProgress(1234, nil) end
		return true
	end, format)
	---@type beat.ytdl.WorkerJob
	local job = {
		id = 4,
		input = "jNQXAC9IVRw",
		container = "m4a",
		dir = "/music/YouTube",
		cacheDir = "/config/cache",
		bundleFile = "/plugins/beat-ytdl.lua",
		eventsAddress = "e",
		cancelAddress = "c"
	}
	local events = collect(job, fake.yt, fs.fs)
	local done = assert(events[#events])
	test.equal(done.artist, "jawed")
	test.equal(done.title, "Me at the zoo")
	test.equal(done.path, "/music/YouTube/jawed - Me at the zoo.m4a")
	local progress = assert(events[2])
	test.equal(progress.kind, "progress")
	test.equal(progress.received, 1234)
	test.equal(progress.total, nil)
end)

test.it("does not overwrite an existing download", function()
	local fs = fakeFs()
	fs.files["/music/YouTube/jawed - Me at the zoo.opus"] = true
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 1,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local fake = fakeYt(info("Me at the zoo", "jawed"), nil, function() return true end, format)
	local events = collect(JOB, fake.yt, fs.fs)
	local done = assert(events[#events])
	test.equal(done.kind, "done")
	test.equal(done.path, "/music/YouTube/jawed - Me at the zoo (2).opus")
end)

test.it("reports an info failure and closes the downloader", function()
	local fs = fakeFs()
	local fake = fakeYt(nil, "HTTP 403 from youtube", function() return true end, nil)
	local events = collect(JOB, fake.yt, fs.fs)
	test.equal(#events, 1)
	local first = assert(events[1])
	test.equal(first.kind, "error")
	test.equal(first.message, "HTTP 403 from youtube")
	test.equal(fake.state.closed, true)
end)

test.it("reports a missing format as an error without downloading", function()
	local fs = fakeFs()
	local downloaded = false
	local fake = fakeYt(info("Song", "Artist"), nil, function()
		downloaded = true
		return true
	end, nil)
	local events = collect(JOB, fake.yt, fs.fs)
	test.equal(downloaded, false)
	local first = assert(events[1])
	test.equal(first.kind, "error")
	local message = assert(first.message)
	test.truthy(message:find("webm", 1, true) ~= nil)
	test.equal(fake.state.closed, true)
end)

test.it("reports a failed download and cleans its partial file", function()
	local fs = fakeFs()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 10,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local fake = fakeYt(info("Song", "Artist"), nil, function() return false, "HTTP 403" end, format)
	local events = collect(JOB, fake.yt, fs.fs)
	local last = assert(events[#events])
	test.equal(last.kind, "error")
	test.equal(last.message, "HTTP 403")
	test.equal(fs.deleted[1], "/music/YouTube/.Artist - Song.jNQXAC9IVRw.part.opus")
end)

test.it("cancels before starting when the cancel channel already has a request", function()
	local fs = fakeFs()
	local created = false
	local fake = fakeYt(info("Song", "Artist"), nil, function() return true end, nil)
	local originalNew = fake.yt.new
	fake.yt.new = function(opts)
		created = true
		return originalNew(opts)
	end
	local events = {}
	---@param event beat.ytdl.WorkerEvent
	local function send(event) events[#events + 1] = event end
	worker.perform(JOB, send, function() return true end, fake.yt, fs.fs, HOOKS)
	test.equal(created, false)
	test.equal(#events, 1)
	test.equal(events[1].kind, "cancelled")
end)

test.it("cancels mid-download from the progress callback and removes the partial file", function()
	local fs = fakeFs()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 10,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local cancelled = false
	local fake = fakeYt(info("Song", "Artist"), nil, function(_, _, onProgress)
		cancelled = true
		if onProgress then onProgress(5, 10) end
		return true
	end, format)
	local events = {}
	---@param event beat.ytdl.WorkerEvent
	local function send(event) events[#events + 1] = event end
	worker.perform(JOB, send, function() return cancelled end, fake.yt, fs.fs, HOOKS)
	local kinds = {}
	for _, event in ipairs(events) do kinds[#kinds + 1] = event.kind end
	test.equal(table.concat(kinds, ","), "started,cancelled")
	test.equal(fs.deleted[1], "/music/YouTube/.Artist - Song.jNQXAC9IVRw.part.opus")
	test.equal(fake.state.closed, true)
end)

test.it("turns a downloader exception into an error event", function()
	local fs = fakeFs()
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 251,
		mimeType = "audio/webm",
		container = "webm",
		codec = "opus",
		bitrate = 160000,
		size = 10,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local fake = fakeYt(info("Song", "Artist"), nil, function()
		error("connection reset")
	end, format)
	local events = collect(JOB, fake.yt, fs.fs)
	local last = assert(events[#events])
	test.equal(last.kind, "error")
	local message = assert(last.message)
	test.truthy(message:find("connection reset", 1, true) ~= nil)
	test.equal(fs.deleted[1], "/music/YouTube/.Artist - Song.jNQXAC9IVRw.part.opus")
end)
