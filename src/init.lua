-- The plugin entry: one service owns the download queue and worker threads, one page shows it,
-- one settings card sets the subfolder and default format.
local beat = require("beat")
local downloads = require("beat-ytdl.downloads")
local formatmenu = require("beat-ytdl.formatmenu")
local page = require("beat-ytdl.page")
local settings = require("beat-ytdl.settings")

return beat.plugin({
	name = "ytdl",
	version = "0.1.0",
	author = "David Cruz",
	description = "Download audio from YouTube",
	requires = { core = "^1.0.0", library = "^1.0.0" },
	setup = function(handle)
		-- The worker thread loads this same bundle from the path the app loaded it from.
		downloads.bundleFile = handle.file
		handle.service("ytdl:downloads", downloads)
		handle.page("ytdl:downloads", page)
		handle.overlay("ytdl:formatMenu", formatmenu)
		handle.nav({
			id = "ytdl:downloads",
			title = "Downloads",
			icon = "musicalNote",
			page = { kind = "ytdl:downloads" },
			order = 60
		})
		handle.settings(settings)
		handle.on("libraryChanged", function(_, _)
			local service = downloads.instance
			if service ~= nil then service:libraryChanged() end
		end)
	end
})
