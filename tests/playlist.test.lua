local test = require("lde-test")
local worker = require("beat-ytdl.worker")

---@return { fs: beat.ytdl.FsModule, made: table<string, boolean>, deleted: string[], moved: { from: string, to: string }[] }
local function fakeFs()
	local made = {}
	local deleted = {}
	local moved = {}
	---@type beat.ytdl.FsModule
	local fs = {
		mkdirAll = function(dir)
			made[dir] = true
			return true
		end,
		exists = function() return false end,
		delete = function(path)
			deleted[#deleted + 1] = path
			return true
		end,
		move = function(from, to)
			moved[#moved + 1] = { from = from, to = to }
			return true
		end
	}
	return { fs = fs, made = made, deleted = deleted, moved = moved }
end

---@class PlaylistTest.State
---@field closed boolean
---@field fetched string?
---@field downloads string[]
---@field thumbnails { url: string, path: string }[]

---@return { yt: beat.ytdl.YtModule, state: PlaylistTest.State, infos: table<string, beat.ytdl.YtInfo> }
local function fakeYt()
	---@type PlaylistTest.State
	local state = { closed = false, fetched = nil, downloads = {}, thumbnails = {} }
	---@type table<string, beat.ytdl.YtInfo>
	local infos = {}
	---@type beat.ytdl.Playlist
	local playlist = {
		id = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
		title = "Hot Pink",
		channel = "Doja Cat - Topic",
		thumbnail = "https://img.example/playlist.jpg",
		items = {
			{ id = "vid00000001", title = "Woman", channel = "Doja Cat", duration = 145, index = 1 },
			{ id = "vid00000002", title = "Cyber Sex", channel = "Doja Cat", duration = 158, index = 2 }
		}
	}
	infos["vid00000001"] = {
		id = "vid00000001",
		title = "Woman",
		author = "Doja Cat - Topic",
		channel = "Doja Cat - Topic",
		duration = 145,
		description = "Provided to YouTube by Kemosabe Records\nWoman · Doja Cat\nHot Pink\n℗ 2019 Kemosabe Records\n",
		uploadDate = "2019-11-07",
		thumbnail = "https://img.example/vid00000001.jpg",
		music = { title = "Woman", artist = "Doja Cat", album = "Hot Pink", year = 2019 },
		client = "test",
		formats = {}
	}
	infos["vid00000002"] = {
		id = "vid00000002",
		title = "Cyber Sex",
		author = "Doja Cat - Topic",
		channel = "Doja Cat - Topic",
		duration = 158,
		description = "Provided to YouTube by Kemosabe Records\nCyber Sex · Doja Cat\nHot Pink\n℗ 2019 Kemosabe Records\n",
		uploadDate = "2019-11-07",
		thumbnail = "https://img.example/vid00000002.jpg",
		music = { title = "Cyber Sex", artist = "Doja Cat", album = "Hot Pink", year = 2019 },
		client = "test",
		formats = {}
	}
	---@type beat.ytdl.YtFormat
	local format = {
		itag = 140,
		mimeType = "audio/mp4",
		container = "m4a",
		codec = "mp4a.40.2",
		bitrate = 128000,
		size = 10,
		drc = false,
		url = "https://example.invalid/audio",
		userAgent = "UA",
		availableAt = 0
	}
	local downloader = {
		info = function(_, input)
			return infos[input], nil
		end,
		playlist = function(_, input)
			state.fetched = input
			return playlist, nil
		end,
		download = function(_, _, path, onProgress)
			state.downloads[#state.downloads + 1] = path
			if onProgress ~= nil then onProgress(5, 10) end
			return true
		end,
		thumbnail = function(_, url, path)
			state.thumbnails[#state.thumbnails + 1] = { url = url, path = path }
			return true
		end,
		close = function()
			state.closed = true
		end
	}
	---@type beat.ytdl.YtModule
	local yt = {
		new = function()
			return downloader
		end,
		bestAudio = function()
			return format
		end
	}
	return { yt = yt, state = state, infos = infos }
end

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
	---@type beat.ytdl.WorkerHooks
	local hooks = { writeTags = function() return true end }
	worker.perform(job, send, notCancelled, yt, fs, hooks)
	return events
end

test.it("downloads a playlist into its folder and tags each track with its index and count", function()
	local fake = fakeYt()
	local fs = fakeFs()
	---@type beat.ytdl.WorkerJob
	local job = {
		id = 9,
		kind = "playlist",
		input = "https://www.youtube.com/playlist?list=OLAK5uy_abcdefghijklmnopqrstuvwxyz",
		container = "m4a",
		dir = "/music/YouTube",
		cacheDir = "/config/ytdl-cache",
		subfolder = "YouTube",
		coverWrite = true,
		cropCover = false
	}
	local events = collect(job, fake.yt, fs.fs)
	local kinds = {}
	for _, event in ipairs(events) do kinds[#kinds + 1] = event.kind end
	test.equal(table.concat(kinds, ","), "started,track,progress,track,progress,done")
	test.equal(fake.state.fetched, job.input)
	test.equal(fake.state.closed, true)
	test.equal(fs.made["/music/YouTube/Hot Pink"], true)

	local done = assert(events[#events])
	test.equal(done.kind, "done")
	test.equal(done.playlist, true)
	test.equal(done.dir, "/music/YouTube/Hot Pink")
	test.equal(done.title, "Hot Pink")
	local tracks = assert(done.tracks)
	test.equal(#tracks, 2)

	local first = assert(tracks[1])
	test.equal(first.path, "/music/YouTube/Hot Pink/01 - Woman.m4a")
	test.equal(first.title, "Woman")
	test.equal(first.artist, "Doja Cat")
	local firstChanges = assert(first.changes)
	test.equal(firstChanges.title, "Woman")
	test.equal(firstChanges.artist, "Doja Cat")
	test.equal(firstChanges.album, "Hot Pink")
	test.equal(firstChanges.albumArtist, "Doja Cat")
	test.equal(firstChanges.track, 1)
	test.equal(firstChanges.trackCount, 2)
	test.equal(firstChanges.date, "2019")
	test.equal(firstChanges.comment, "https://www.youtube.com/watch?v=vid00000001\nProvided to YouTube by Kemosabe Records")
	test.equal(firstChanges.cover, "/config/ytdl-cache/covers/vid00000001.jpg")

	local second = assert(tracks[2])
	test.equal(second.path, "/music/YouTube/Hot Pink/02 - Cyber Sex.m4a")
	local secondChanges = assert(second.changes)
	test.equal(secondChanges.track, 2)
	test.equal(secondChanges.trackCount, 2)
	test.equal(secondChanges.title, "Cyber Sex")
	test.equal(secondChanges.album, "Hot Pink")
	test.equal(#fake.state.downloads, 2)
	test.equal(fake.state.downloads[1], "/music/YouTube/Hot Pink/.01 - Woman.part.m4a")
	test.equal(fake.state.downloads[2], "/music/YouTube/Hot Pink/.02 - Cyber Sex.part.m4a")
	local firstMove = assert(fs.moved[1])
	local secondMove = assert(fs.moved[2])
	test.equal(firstMove.to, first.path)
	test.equal(secondMove.to, second.path)
	test.equal(#fake.state.thumbnails, 2)
	local firstThumb = assert(fake.state.thumbnails[1])
	test.equal(firstThumb.url, "https://img.example/vid00000001.jpg")
end)

test.it("downloads only the selected playlist items when the preview passes them", function()
	local fake = fakeYt()
	local fs = fakeFs()
	---@type beat.ytdl.WorkerJob
	local job = {
		id = 10,
		kind = "playlist",
		input = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
		container = "webm",
		dir = "/music/YouTube",
		cacheDir = "/config/ytdl-cache",
		subfolder = "YouTube",
		coverWrite = false,
		cropCover = true,
		trackCount = 2,
		playlistInfo = {
			id = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
			title = "Hot Pink",
			channel = "Doja Cat - Topic"
		},
		items = {
			{ id = "vid00000002", title = "Cyber Sex", channel = "Doja Cat", duration = 158, index = 2 }
		}
	}
	local events = collect(job, fake.yt, fs.fs)
	test.equal(fake.state.fetched, nil)
	local done = assert(events[#events])
	test.equal(done.kind, "done")
	local tracks = assert(done.tracks)
	test.equal(#tracks, 1)
	local only = assert(tracks[1])
	test.equal(only.path, "/music/YouTube/Hot Pink/02 - Cyber Sex.opus")
	local changes = assert(only.changes)
	test.equal(changes.track, 2)
	test.equal(changes.trackCount, 2)
	test.equal(changes.cover, nil)
end)
