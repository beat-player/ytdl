local test = require("lde-test")
local search = require("beat-ytdl.search")

test.it("cleans a search query and adds album for the playlist tab", function()
	test.equal(search.cleanQuery("  doja   cat   hot pink  "), "doja cat hot pink")
	test.equal(search.cleanQuery('  "Hot Pink"  '), "Hot Pink")
	test.equal(search.albumQuery("doja cat hot pink"), "doja cat hot pink album")
	test.equal(search.albumQuery("doja cat hot pink album"), "doja cat hot pink album")
	test.equal(search.albumQuery(""), "")
end)

test.it("counts audio and music-video tracks from their titles", function()
	local audio, video = search.trackKinds({
		{ title = "Cyber Sex" },
		{ title = "Won't Bite (Official Audio)" },
		{ title = "Rules (Official Video)" },
		{ title = "Say So (Official Music Video)" }
	})
	test.equal(audio, 2)
	test.equal(video, 2)
end)

test.it("ranks YouTube Music album playlists ahead of ordinary ones", function()
	---@type beat.ytdl.YtSearchItem[]
	local items = {
		{
			kind = "playlist",
			id = "PLnormal123456",
			title = "Doja Cat Mix",
			channel = "Some Listener",
			videoCount = 50,
			thumbnail = ""
		},
		{
			kind = "playlist",
			id = "PLfullalbum123",
			title = "Doja Cat - Hot Pink (Full Album)",
			channel = "Music Uploads",
			videoCount = 12,
			thumbnail = ""
		},
		{
			kind = "playlist",
			id = "OLAK5uy_hotpink",
			title = "Hot Pink",
			channel = "Doja Cat - Topic",
			videoCount = 12,
			thumbnail = ""
		}
	}
	local ranked = search.rankItems(items, "doja cat hot pink", "playlist")
	test.equal(ranked[1] and ranked[1].id, "OLAK5uy_hotpink")
	test.equal(ranked[2] and ranked[2].id, "PLfullalbum123")
	test.equal(ranked[3] and ranked[3].id, "PLnormal123456")
	test.equal(search.isAlbumPlaylist(assert(ranked[1])), true)
	test.equal(search.isAlbumPlaylist(assert(ranked[3])), false)

	local unchanged = search.rankItems(items, "doja cat hot pink", "video")
	test.equal(unchanged[1] and unchanged[1].id, "PLnormal123456")
end)

test.it("prefers the album of audio tracks over a music-video playlist", function()
	---@type beat.ytdl.YtSearchItem[]
	local items = {
		{
			kind = "playlist",
			id = "OLAK5uy_nN6ToczJSrgaKwaWT3jyvNgedNcs2D94Y",
			title = "Hot Pink",
			channel = "Doja Cat",
			videoCount = 12,
			audioTracks = 7,
			videoTracks = 5,
			thumbnail = ""
		},
		{
			kind = "playlist",
			id = "PLJd2wQJpxe4Pt4HqLVAYbB8EbxMyNyeTb",
			title = "Doja Cat - Hot Pink (Full Album)",
			channel = "Ken",
			videoCount = 12,
			audioTracks = 12,
			videoTracks = 0,
			thumbnail = ""
		},
		{
			kind = "playlist",
			id = "PL9tY0BWXOZFthZXk9pPDj9Bnl7ArYwUjc",
			title = "Doja Cat 'Hot Pink' Album",
			channel = "Vevo",
			videoCount = 12,
			audioTracks = 0,
			videoTracks = 12,
			thumbnail = ""
		}
	}
	local ranked = search.rankItems(items, "doja cat hot pink", "playlist")
	test.equal(ranked[1] and ranked[1].id, "PLJd2wQJpxe4Pt4HqLVAYbB8EbxMyNyeTb")
	-- The music-video playlist stays in the results rather than being filtered out.
	test.equal(ranked[2] and ranked[2].id, "OLAK5uy_nN6ToczJSrgaKwaWT3jyvNgedNcs2D94Y")
	test.equal(ranked[3] and ranked[3].id, "PL9tY0BWXOZFthZXk9pPDj9Bnl7ArYwUjc")
end)
