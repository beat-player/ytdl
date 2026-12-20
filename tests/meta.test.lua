local test = require("lde-test")
local meta = require("beat-ytdl.meta")

---@class MetaTest.Fields
---@field id string?
---@field title string?
---@field channel string?
---@field author string?
---@field description string?
---@field uploadDate string?
---@field music beat.ytdl.MusicInfo?

---@param overrides MetaTest.Fields?
---@return beat.ytdl.Info
local function video(overrides)
	local fields = overrides or {}
	---@type beat.ytdl.Info
	local info = {
		id = fields.id or "jNQXAC9IVRw",
		title = fields.title or "Me at the zoo",
		channel = fields.channel or "jawed",
		author = fields.author or "jawed",
		duration = 19,
		description = fields.description or "The first video on YouTube.\nMore about it.",
		uploadDate = fields.uploadDate or "2005-04-24",
		thumbnail = "https://img.example/thumb.jpg",
		music = fields.music
	}
	return info
end

test.it("maps a YouTube music upload from its music metadata", function()
	local info = video({
		title = "Woman",
		channel = "Doja Cat - Topic",
		author = "Doja Cat - Topic",
		description = "Provided to YouTube by Kemosabe Records\n\nWoman · Doja Cat\nHot Pink\n℗ 2019 Kemosabe Records\nReleased on: 2019-11-07\n",
		music = { title = "Woman", artist = "Doja Cat", album = "Hot Pink", year = 2019 }
	})
	local changes = meta.changes(info, { subfolder = "YouTube" })
	test.equal(changes.title, "Woman")
	test.equal(changes.artist, "Doja Cat")
	test.equal(changes.album, "Hot Pink")
	test.equal(changes.albumArtist, "Doja Cat")
	test.equal(changes.date, "2019")
	test.equal(changes.comment, "https://www.youtube.com/watch?v=jNQXAC9IVRw\nProvided to YouTube by Kemosabe Records")
	test.equal(changes.track, nil)
	test.equal(changes.trackCount, nil)
	test.equal(changes.cover, nil)
end)

test.it("splits a plain Artist - Title and gives a single its cleaned title as the album", function()
	local info = video({ title = "Daft Punk - Around the World", channel = "Daft Punk", author = "Daft Punk" })
	local artist, title = meta.artistTitle(info)
	test.equal(artist, "Daft Punk")
	test.equal(title, "Around the World")

	local changes = meta.changes(info, { subfolder = "YouTube", cover = "/cache/covers/id.jpg" })
	test.equal(changes.title, "Around the World")
	test.equal(changes.artist, "Daft Punk")
	test.equal(changes.album, "Around the World")
	test.equal(changes.albumArtist, "Daft Punk")
	test.equal(changes.date, "2005-04-24")
	test.equal(changes.comment, "https://www.youtube.com/watch?v=jNQXAC9IVRw\nThe first video on YouTube.")
	test.equal(changes.cover, "/cache/covers/id.jpg")
end)

test.it("falls back to the channel when the title has no artist split", function()
	local info = video({ title = "Me at the zoo", channel = "jawed" })
	local artist, title = meta.artistTitle(info)
	test.equal(artist, "jawed")
	test.equal(title, "Me at the zoo")
	local changes = meta.changes(info, { subfolder = "" })
	test.equal(changes.album, "Me at the zoo")
	test.equal(changes.albumArtist, "jawed")
end)

test.it("strips YouTube promotional suffixes and a featured tail from plain titles", function()
	local artist, title = meta.artistTitle(video({
		title = "Doja Cat - Won't Bite (Official Audio) ft. Smino",
		channel = "Doja Cat"
	}))
	test.equal(artist, "Doja Cat")
	test.equal(title, "Won't Bite")

	local _, rules = meta.artistTitle(video({ title = "Doja Cat - Rules (Official Video)", channel = "Doja Cat" }))
	test.equal(rules, "Rules")
end)

test.it("cleans the JVKE single title and tags it as its own album", function()
	local info = video({
		title = "JVKE - this is what falling in love feels like (Official Video)",
		channel = "JVKE"
	})
	local artist, title = meta.artistTitle(info)
	test.equal(artist, "JVKE")
	test.equal(title, "this is what falling in love feels like")
	local changes = meta.changes(info, { subfolder = "YouTube" })
	test.equal(changes.album, "this is what falling in love feels like")
	test.equal(changes.albumArtist, "JVKE")
end)

test.it("strips video and lyric decorations but keeps feature and remix tags", function()
	local _, title = meta.artistTitle(video({
		title = "Artist - Song (feat. Guest) [Official Audio] (Remix) (Lyrics)",
		channel = "Artist"
	}))
	test.equal(title, "Song (feat. Guest) (Remix)")
end)

test.it("keeps one playlist album artist across tracks", function()
	local changes = meta.changes(video({
		id = "vid00000012",
		title = "Doja Cat, Tyga - Juicy (Official Video)",
		channel = "Doja Cat"
	}), {
		subfolder = "YouTube",
		playlist = { id = "OLAK5uy_abc", title = "Hot Pink", channel = "Doja Cat" },
		index = 12,
		trackCount = 12
	})
	test.equal(changes.artist, "Doja Cat, Tyga")
	test.equal(changes.album, "Hot Pink")
	test.equal(changes.albumArtist, "Doja Cat")
end)

test.it("tags a playlist item with the playlist album, index and count", function()
	local info = video({
		id = "vid00000002",
		title = "Cyber Sex",
		channel = "Doja Cat - Topic",
		author = "Doja Cat - Topic",
		music = { title = "Cyber Sex", artist = "Doja Cat", album = "Hot Pink", year = 2019 }
	})
	local changes = meta.changes(info, {
		subfolder = "YouTube",
		playlist = { id = "OLAK5uy_abc", title = "Hot Pink", channel = "Doja Cat - Topic" },
		index = 2,
		trackCount = 12
	})
	test.equal(changes.title, "Cyber Sex")
	test.equal(changes.artist, "Doja Cat")
	test.equal(changes.album, "Hot Pink")
	test.equal(changes.albumArtist, "Doja Cat")
	test.equal(changes.track, 2)
	test.equal(changes.trackCount, 12)
end)

test.it("prefers a track's music album over a playlist's display title", function()
	local info = video({
		id = "vid00000003",
		title = "Cyber Sex",
		channel = "Doja Cat - Topic",
		author = "Doja Cat - Topic",
		music = { title = "Won't Bite", artist = "Doja Cat · Smino", album = "Hot Pink", year = 2019 }
	})
	local changes = meta.changes(info, {
		subfolder = "YouTube",
		playlist = { id = "PLfullalbum123", title = "Doja Cat - Hot Pink (Full Album)", channel = "Ken" },
		index = 2,
		trackCount = 12
	})
	test.equal(changes.artist, "Doja Cat · Smino")
	test.equal(changes.album, "Hot Pink")
	test.equal(changes.albumArtist, "Doja Cat")
end)

test.it("centre-crops a 16:9 thumbnail to a square unless told to keep it", function()
	local box = meta.cropBox(1280, 720, false)
	test.equal(box and box.x, 280)
	test.equal(box and box.y, 0)
	test.equal(box and box.size, 720)
	test.equal(meta.shouldCrop(1280, 720, false), true)

	local tall = meta.cropBox(720, 1280, false)
	test.equal(tall and tall.x, 0)
	test.equal(tall and tall.y, 280)
	test.equal(tall and tall.size, 720)

	test.equal(meta.shouldCrop(512, 512, false), false)
	test.equal(meta.cropBox(512, 512, false), nil)
	test.equal(meta.cropBox(1280, 720, true), nil)
	test.equal(meta.shouldCrop(1280, 720, true), false)
	test.equal(meta.cropBox(nil, 720, false), nil)
end)

test.it("builds a YouTube thumbnail url from a video id", function()
	test.equal(meta.videoThumbnail("vid00000001"), "https://i.ytimg.com/vi/vid00000001/mqdefault.jpg")
	test.equal(meta.videoThumbnail(""), nil)
end)

test.it("reads the video id back from the comment's link", function()
	test.equal(
		meta.videoIdFromComment("https://www.youtube.com/watch?v=vid00000001\nSome description"),
		"vid00000001"
	)
	test.equal(meta.videoIdFromComment("https://youtu.be/vid00000002"), "vid00000002")
	test.equal(meta.videoIdFromComment("https://www.youtube.com/shorts/vid00000003"), "vid00000003")
	test.equal(meta.videoIdFromComment("https://www.youtube.com/embed/vid00000004"), "vid00000004")
	test.equal(meta.videoIdFromComment("no link here\nMore text"), nil)
	test.equal(meta.videoIdFromComment(nil), nil)
end)
