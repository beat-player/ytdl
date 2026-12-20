local test = require("lde-test")
local naming = require("beat-ytdl.naming")

test.it("splits an Artist - Title video title into its artist and track", function()
	local artist, title = naming.split("Daft Punk - Around the World", "Daft Punk")
	test.equal(artist, "Daft Punk")
	test.equal(title, "Around the World")

	artist, title = naming.split("  Artist Name - Track name  ", "Channel")
	test.equal(artist, "Artist Name")
	test.equal(title, "Track name")
end)

test.it("falls back to the channel when a title has no usable separator", function()
	local artist, title = naming.split("A Very Long Song Title", "Some Channel")
	test.equal(artist, "Some Channel")
	test.equal(title, "A Very Long Song Title")

	artist, title = naming.split("A - ", "Some Channel")
	test.equal(artist, "Some Channel")
	test.equal(title, "A -")

	artist, title = naming.split(" - B", "Some Channel")
	test.equal(artist, "Some Channel")
	test.equal(title, "- B")

	artist, title = naming.split(nil, "Some Channel")
	test.equal(artist, "Some Channel")
	test.equal(title, "")
end)

test.it("builds safe file names from artist, title and id", function()
	test.equal(naming.fileName("Artist", "Song", "abcdefghijk", "webm"), "Artist - Song.webm")
	test.equal(naming.fileName("", "Song", "abcdefghijk", "m4a"), "Song.m4a")
	test.equal(naming.fileName("Artist", "", "abcdefghijk", "webm"), "Artist.webm")
	test.equal(naming.fileName("", "", "abcdefghijk", "webm"), "abcdefghijk.webm")
	test.equal(naming.fileName("A/B", "C:D*E?F\"G<H>I|J", "abcdefghijk", "webm"), "A B - C D E F G H I J.webm")
	test.equal(naming.fileName(" .Artist. ", "..Song.. ", "abcdefghijk"), "Artist - Song")
	test.equal(naming.fileName("", "..", "abcdefghijk"), "abcdefghijk")
	test.equal(naming.fileName("", "", ""), "audio")
end)

test.it("does not cut a UTF-8 code point when shortening a long name", function()
	local long = string.rep("é", 100)
	local name = naming.fileName("", long, "id", "webm")
	test.truthy(#name <= 125, "the stem is bounded")
	test.truthy(#name < #long + 5)
	-- Every byte after the extension must decode as whole UTF-8 sequences.
	local stem = name:match("^(.*)%.webm$")
	test.truthy(stem ~= nil)
	test.truthy(stem:find("é", 1, true) ~= nil or #stem > 0)
	test.equal(#stem % 2, 0, "é is two bytes, so a whole number of them fit")
end)

test.it("avoids overwriting a file that is already there", function()
	local taken = { ["Artist - Song.webm"] = true, ["Artist - Song (2).webm"] = true }
	local name = naming.availableName("Artist", "Song", "abcdefghijk", "webm", function(candidate)
		return taken[candidate] == true
	end)
	test.equal(name, "Artist - Song (3).webm")

	local free = naming.availableName("Artist", "Song", "abcdefghijk", "webm", function() return false end)
	test.equal(free, "Artist - Song.webm")

	test.equal(naming.nameAt("Artist - Song", "webm", "abcdefghijk", 1), "Artist - Song.webm")
	test.equal(naming.nameAt("Artist - Song", "webm", "abcdefghijk", 2), "Artist - Song (2).webm")
	test.equal(naming.nameAt("Artist - Song", "webm", "abcdefghijk", 1000), "Artist - Song [abcdefghijk].webm")
end)

test.it("maps formats to containers and extensions", function()
	test.equal(naming.container("webm"), "webm")
	test.equal(naming.container("m4a"), "m4a")
	test.equal(naming.container("opus"), "webm")
	test.equal(naming.container("aac"), "m4a")
	test.equal(naming.container(nil), "webm")
	test.equal(naming.extension("webm"), "opus")
	test.equal(naming.extension("opus"), "opus")
	test.equal(naming.extension("m4a"), "m4a")
	test.equal(naming.extension("aac"), "m4a")
	test.equal(naming.extension(nil), "opus")

	test.equal(naming.folder("YouTube"), "YouTube")
	test.equal(naming.folder(""), "YouTube")
	test.equal(naming.folder("Music/YouTube"), "Music/YouTube")
	test.equal(naming.folder(" / .. / Music / .. / YouTube / "), "Music/YouTube")
	test.equal(naming.folder("bad:name?"), "bad name")
	test.equal(naming.folder(".."), "YouTube")
end)

test.it("uses the subfolder as the album or falls back to the channel", function()
	test.equal(naming.album("YouTube", "Some Channel"), "YouTube")
	test.equal(naming.album("My Music", "Some Channel"), "My Music")
	test.equal(naming.album("", "Some Channel"), "Some Channel")
	test.equal(naming.album(nil, nil), "YouTube")
end)

test.it("numbers playlist tracks and keeps them inside their playlist folder", function()
	test.equal(naming.trackFileName(1, "Woman", "vid00000001", "m4a"), "01 - Woman.m4a")
	test.equal(naming.trackFileName(12, "Cyber Sex", "vid00000002", "opus"), "12 - Cyber Sex.opus")
	test.equal(naming.trackFileName(3, "A/B: C?", "vid00000003"), "03 - A B C")
	test.equal(naming.trackFileName(4, "", "vid00000004", "m4a"), "04 - vid00000004.m4a")
	test.equal(naming.trackFileName(0, "Song"), "01 - Song")

	local taken = { ["01 - Woman.m4a"] = true, ["01 - Woman (2).m4a"] = true }
	test.equal(
		naming.availableTrackName(1, "Woman", "vid00000001", "m4a", function(name) return taken[name] == true end),
		"01 - Woman (3).m4a"
	)
	test.equal(
		naming.availableTrackName(1, "Woman", "vid00000001", "m4a", function() return false end),
		"01 - Woman.m4a"
	)

	test.equal(naming.playlistFolder("Hot Pink", "OLAK5uy_abc"), "Hot Pink")
	test.equal(naming.playlistFolder(" A/B: Album? ", "id"), "A B Album")
	test.equal(naming.playlistFolder("", "OLAK5uy_abc"), "OLAK5uy_abc")
	test.equal(naming.playlistFolder("   ", ""), "Playlist")
	test.equal(naming.playlistFolder("..", "id"), "id")
end)

test.it("names hidden partial files with the final extension", function()
	test.equal(naming.partialPath("/music/YouTube/Artist - Song.webm"), "/music/YouTube/.Artist - Song.part.webm")
	test.equal(naming.partialPath("jawed - Me at the zoo.m4a"), ".jawed - Me at the zoo.part.m4a")
	test.equal(naming.partialPath("C:\\Music\\Song.m4a"), "C:\\Music\\.Song.part.m4a")
	test.equal(naming.partialPath("/music/song"), "/music/.song.part")
end)
