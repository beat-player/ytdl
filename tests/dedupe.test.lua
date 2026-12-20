local test = require("lde-test")
local worker = require("beat-ytdl.worker")
local naming = require("beat-ytdl.naming")

---@class DedupeTest.Env
---@field fs beat.ytdl.FsModule
---@field files table<string, boolean>
---@field contents table<string, string>
---@field tags table<string, string>
---@field made table<string, boolean>
---@field downloads string[]
---@field completed string[]
---@field infos string[]
---@field failIds table<string, boolean>
---@field hooks beat.ytdl.WorkerHooks
---@field yt beat.ytdl.YtModule

---@param opts { infos: table<string, beat.ytdl.YtInfo>, failIds: table<string, boolean>? }
---@return DedupeTest.Env
local function environment(opts)
	---@type table<string, boolean>
	local files = {}
	---@type table<string, string>
	local contents = {}
	---@type table<string, string>
	local tags = {}
	---@type table<string, boolean>
	local made = {}
	---@type string[]
	local downloads = {}
	---@type string[]
	local completed = {}
	---@type string[]
	local infos = {}
	local failIds = opts.failIds or {}
	local lastId = nil
	---@type beat.ytdl.FsModule
	local fs = {
		mkdirAll = function(dir)
			made[dir] = true
			return true
		end,
		exists = function(p) return files[p] == true end,
		delete = function(p)
			files[p] = nil
			contents[p] = nil
			tags[p] = nil
			return true
		end,
		move = function(from, to)
			contents[to] = contents[from]
			tags[to] = tags[from]
			files[to] = files[from]
			files[from] = nil
			contents[from] = nil
			tags[from] = nil
			return true
		end,
		read = function(p) return contents[p] end,
		write = function(p, content)
			contents[p] = content
			files[p] = true
			return true
		end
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
			infos[#infos + 1] = input
			lastId = input
			return opts.infos[input], nil
		end,
		download = function(_, _, file, onProgress)
			downloads[#downloads + 1] = file
			if lastId ~= nil and failIds[lastId] == true then return false, "HTTP 403" end
			files[file] = true
			contents[file] = "audio:" .. tostring(lastId)
			tags[file] = lastId
			completed[#completed + 1] = file
			if onProgress ~= nil then onProgress(1, 1) end
			return true
		end,
		close = function() end
	}
	---@type beat.ytdl.YtModule
	local yt = {
		new = function() return downloader end,
		bestAudio = function() return format end
	}
	---@type beat.ytdl.WorkerHooks
	local hooks = {
		readTags = function(file) return tags[file] end,
		writeTags = function(file)
			-- The fake downloader already put the id in the temp file's fake tags; moving the
			-- file carries those tags to the final name.
			return files[file] == true and tags[file] ~= nil
		end
	}
	return {
		fs = fs,
		files = files,
		contents = contents,
		tags = tags,
		made = made,
		downloads = downloads,
		completed = completed,
		infos = infos,
		failIds = failIds,
		hooks = hooks,
		yt = yt
	}
end

---@param id string
---@param title string
---@param channel string?
---@return beat.ytdl.YtInfo
local function trackInfo(id, title, channel)
	local artist = channel or "Doja Cat"
	return {
		id = id,
		title = title,
		author = artist .. " - Topic",
		channel = artist .. " - Topic",
		duration = 145,
		description = "Provided to YouTube by Example\n" .. title .. " · " .. artist .. "\nHot Pink\n",
		uploadDate = "2019-11-07",
		thumbnail = "https://img.example/" .. id .. ".jpg",
		music = { title = title, artist = artist, album = "Hot Pink", year = 2019 },
		client = "test",
		formats = {}
	}
end

---@param id number
---@param container "webm"|"m4a"
---@return beat.ytdl.WorkerJob
local function playlistJob(id, container)
	return {
		id = id,
		kind = "playlist",
		input = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
		container = container,
		dir = "/music/YouTube",
		cacheDir = "/config/ytdl-cache",
		subfolder = "YouTube",
		coverWrite = false,
		cropCover = false,
		playlistInfo = {
			id = "OLAK5uy_abcdefghijklmnopqrstuvwxyz",
			title = "Hot Pink",
			channel = "Doja Cat"
		},
		items = {
			{ id = "vid00000001", title = "Woman", channel = "Doja Cat", duration = 145, index = 1 },
			{ id = "vid00000002", title = "Cyber Sex", channel = "Doja Cat", duration = 158, index = 2 }
		},
		trackCount = 2
	}
end

---@param id number
---@param videoId string
---@return beat.ytdl.WorkerJob
local function videoJob(id, videoId)
	return {
		id = id,
		kind = "video",
		input = videoId,
		videoId = videoId,
		container = "m4a",
		dir = "/music/YouTube",
		cacheDir = "/config/ytdl-cache",
		subfolder = "YouTube",
		coverWrite = false,
		cropCover = false
	}
end

---@param job beat.ytdl.WorkerJob
---@param env DedupeTest.Env
---@return beat.ytdl.WorkerEvent[]
local function collect(job, env)
	local events = {}
	---@param event beat.ytdl.WorkerEvent
	local function send(event) events[#events + 1] = event end
	---@return boolean
	local function notCancelled() return false end
	worker.perform(job, send, notCancelled, env.yt, env.fs, env.hooks)
	return events
end

---@param events beat.ytdl.WorkerEvent[]
---@return beat.ytdl.WorkerEvent
local function doneOf(events)
	local last = assert(events[#events])
	test.equal(last.kind, "done")
	return last
end

---@param event beat.ytdl.WorkerEvent
---@return beat.ytdl.DownloadedTrack[]
local function tracksOf(event)
	return assert(event.tracks)
end

test.it("downloads an album once and skips every track when it is downloaded again", function()
	---@type table<string, beat.ytdl.YtInfo>
	local infos = {
		vid00000001 = trackInfo("vid00000001", "Woman"),
		vid00000002 = trackInfo("vid00000002", "Cyber Sex")
	}
	local env = environment({ infos = infos })
	local first = collect(playlistJob(1, "m4a"), env)
	local firstDone = doneOf(first)
	local firstTracks = tracksOf(firstDone)
	test.equal(#firstTracks, 2)
	test.equal(firstDone.skippedCount, 0)
	test.equal(#env.downloads, 2)
	local firstTrack = assert(firstTracks[1])
	local secondTrack = assert(firstTracks[2])
	local paths = { firstTrack.path, secondTrack.path }
	test.equal(paths[1], "/music/YouTube/Hot Pink/01 - Woman.m4a")
	test.equal(paths[2], "/music/YouTube/Hot Pink/02 - Cyber Sex.m4a")

	local infoCalls = #env.infos
	local second = collect(playlistJob(2, "m4a"), env)
	local secondDone = doneOf(second)
	local secondTracks = tracksOf(secondDone)
	test.equal(#env.downloads, 2, "the second run downloads nothing")
	test.equal(#env.infos, infoCalls, "the second run reads no track info")
	test.equal(secondDone.skippedCount, 2)
	test.equal(#secondTracks, 2)
	for at, track in ipairs(secondTracks) do
		test.equal(track.skipped, true)
		test.equal(track.path, paths[at])
		test.equal(track.changes, nil, "an existing file is not retagged")
	end
	test.equal(env.files[paths[1]], true)
	test.equal(env.files[paths[2]], true)
	test.equal(env.files["/music/YouTube/Hot Pink/01 - Woman (2).m4a"], nil)
	test.equal(env.files["/music/YouTube/Hot Pink/02 - Cyber Sex (2).m4a"], nil)
end)

test.it("re-downloads only a track whose file was deleted", function()
	---@type table<string, beat.ytdl.YtInfo>
	local infos = {
		vid00000001 = trackInfo("vid00000001", "Woman"),
		vid00000002 = trackInfo("vid00000002", "Cyber Sex")
	}
	local env = environment({ infos = infos })
	local firstDone = doneOf(collect(playlistJob(1, "m4a"), env))
	local firstTracks = tracksOf(firstDone)
	local deletedTrack = assert(firstTracks[1])
	local untouchedTrack = assert(firstTracks[2])
	local deletedPath = deletedTrack.path
	local untouchedPath = untouchedTrack.path
	env.fs.delete(deletedPath)

	local second = collect(playlistJob(2, "m4a"), env)
	local secondDone = doneOf(second)
	local secondTracks = tracksOf(secondDone)
	test.equal(#env.downloads, 3, "only the missing track is fetched")
	test.equal(env.downloads[3], naming.partialPath(deletedPath))
	test.equal(secondDone.skippedCount, 1)
	test.equal(#secondTracks, 2)
	local reDownloaded = assert(secondTracks[1])
	local stillThere = assert(secondTracks[2])
	test.equal(reDownloaded.skipped, nil)
	test.equal(reDownloaded.path, deletedPath)
	test.equal(stillThere.skipped, true)
	test.equal(stillThere.path, untouchedPath)
	test.equal(env.files[deletedPath], true)
	test.equal(env.files["/music/YouTube/Hot Pink/01 - Woman (2).m4a"], nil)
end)

test.it("keeps two different videos with the same title under unique names", function()
	---@type beat.ytdl.YtInfo
	local infoA = {
		id = "vidA",
		title = "Song",
		author = "Artist",
		channel = "Artist",
		duration = 10,
		client = "test",
		formats = {}
	}
	---@type beat.ytdl.YtInfo
	local infoB = {
		id = "vidB",
		title = "Song",
		author = "Artist",
		channel = "Artist",
		duration = 10,
		client = "test",
		formats = {}
	}
	---@type table<string, beat.ytdl.YtInfo>
	local infos = { vidA = infoA, vidB = infoB }
	local env = environment({ infos = infos })
	local first = doneOf(collect(videoJob(1, "vidA"), env))
	local second = doneOf(collect(videoJob(2, "vidB"), env))
	test.equal(first.path, "/music/YouTube/Artist - Song.m4a")
	test.equal(second.path, "/music/YouTube/Artist - Song (2).m4a")
	test.equal(env.files[first.path], true)
	test.equal(env.files[second.path], true)
	test.equal(#env.downloads, 2)

	-- Even with the index gone, the comments' video ids pick the same videos back up.
	env.fs.delete("/config/ytdl-cache/downloads.idx")
	local againA = doneOf(collect(videoJob(3, "vidA"), env))
	local againB = doneOf(collect(videoJob(4, "vidB"), env))
	test.equal(againA.path, first.path)
	test.equal(againA.skippedCount, 1)
	test.equal(againB.path, second.path)
	test.equal(againB.skippedCount, 1)
	test.equal(#env.downloads, 2, "neither video is downloaded again")
	test.equal(env.files["/music/YouTube/Artist - Song (3).m4a"], nil)
end)

test.it("keeps completed tracks when a later track fails and downloads only the failed one on retry", function()
	---@type table<string, beat.ytdl.YtInfo>
	local infos = {
		vid00000001 = trackInfo("vid00000001", "Woman"),
		vid00000002 = trackInfo("vid00000002", "Cyber Sex")
	}
	local env = environment({ infos = infos, failIds = { vid00000002 = true } })
	local first = collect(playlistJob(1, "m4a"), env)
	local last = assert(first[#first])
	test.equal(last.kind, "error")
	test.equal(env.files["/music/YouTube/Hot Pink/01 - Woman.m4a"], true)
	test.equal(#env.completed, 1)

	env.failIds["vid00000002"] = false
	local retry = collect(playlistJob(1, "m4a"), env)
	local done = doneOf(retry)
	local doneTracks = tracksOf(done)
	test.equal(#env.completed, 2, "only the failed track downloads on retry")
	test.equal(env.completed[2], naming.partialPath("/music/YouTube/Hot Pink/02 - Cyber Sex.m4a"))
	test.equal(done.skippedCount, 1)
	test.equal(#doneTracks, 2)
	local kept = assert(doneTracks[1])
	local retried = assert(doneTracks[2])
	test.equal(kept.skipped, true)
	test.equal(retried.skipped, nil)
	test.equal(env.files["/music/YouTube/Hot Pink/01 - Woman (2).m4a"], nil)
end)
