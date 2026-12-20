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
---@field hooks beat.ytdl.WorkerHooks
---@field yt beat.ytdl.YtModule

---@param opts { infos: table<string, beat.ytdl.YtInfo> }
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
		hooks = hooks,
		yt = yt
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
