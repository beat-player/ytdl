-- The small index of video ids already written into the music folder, kept in the cache folder.
-- Only the download service writes it, on the UI thread, so downloads running at once never
-- overwrite each other's entries; workers only read it. A track downloaded before the index
-- existed is still recognised by the URL in its comment tag (see the worker's `targetPath`).
local path = require("path")

local index = {}

local FILE = "downloads.idx"

---@param text string
---@return string
local function escapeField(text)
	return (text:gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"):gsub("\r", "\\r"))
end

---@param text string
---@return string
local function unescapeField(text)
	return (text:gsub("\\(.)", function(char)
		if char == "t" then return "\t" end
		if char == "n" then return "\n" end
		if char == "r" then return "\r" end
		if char == "\\" then return "\\" end
		return char
	end))
end

---@class beat.ytdl.DownloadIndex
---@field file string?
---@field entries table<string, string>
---@field fs beat.ytdl.FsModule

---@param cacheDir string?
---@param fs beat.ytdl.FsModule
---@return beat.ytdl.DownloadIndex
function index.open(cacheDir, fs)
	local file = nil
	if type(cacheDir) == "string" and cacheDir ~= "" then
		file = path.join(cacheDir, FILE)
	end
	---@type table<string, string>
	local entries = {}
	if file ~= nil and type(fs.read) == "function" then
		local text = fs.read(file)
		if type(text) == "string" then
			for line in text:gmatch("[^\r\n]+") do
				local id, stored = line:match("^([^\t]+)\t(.+)$")
				if id ~= nil and id ~= "" then entries[id] = unescapeField(stored) end
			end
		end
	end
	return { file = file, entries = entries, fs = fs }
end

---@param idx beat.ytdl.DownloadIndex
function index.save(idx)
	if idx.file == nil or type(idx.fs.write) ~= "function" then return end
	local lines = {}
	for id, stored in pairs(idx.entries) do
		lines[#lines + 1] = id .. "\t" .. escapeField(stored)
	end
	table.sort(lines)
	local content = #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
	local dir = path.dirname(idx.file)
	if type(idx.fs.mkdirAll) == "function" and dir ~= nil and dir ~= "" then
		pcall(idx.fs.mkdirAll, dir)
	end
	pcall(idx.fs.write, idx.file, content)
end

---@param idx beat.ytdl.DownloadIndex
---@param id string?
---@param file string?
function index.remember(idx, id, file)
	if type(id) ~= "string" or id == "" then return end
	if type(file) ~= "string" or file == "" then return end
	if idx.entries[id] == file then return end
	idx.entries[id] = file
	index.save(idx)
end

---@param idx beat.ytdl.DownloadIndex
---@param id string?
---@return string?
function index.find(idx, id)
	if type(id) ~= "string" or id == "" then return nil end
	local file = idx.entries[id]
	if type(file) ~= "string" or file == "" then return nil end
	if not idx.fs.exists(file) then
		idx.entries[id] = nil
		return nil
	end
	return file
end

return index
