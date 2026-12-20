-- Small pure formatting helpers for the download list: byte counts and download progress.
local format = {}

local UNITS = { "B", "KB", "MB", "GB" }

--- A byte count in the shortest unit that keeps it readable, like `1.4 MB`.
---@param bytes number
---@return string
function format.bytes(bytes)
	if type(bytes) ~= "number" or bytes ~= bytes or bytes < 0 then return "0 B" end
	local value = bytes
	local unit = 1
	while value >= 1024 and unit < #UNITS do
		value = value / 1024
		unit = unit + 1
	end
	if unit == 1 then return string.format("%d B", math.floor(value + 0.5)) end
	if value >= 100 then return string.format("%d %s", math.floor(value + 0.5), UNITS[unit]) end
	return string.format("%.1f %s", value, UNITS[unit])
end

--- How far a download is, 0..1, when the total is known; nil when it cannot be told yet.
---@param received number
---@param total number?
---@return number?
function format.fraction(received, total)
	if type(total) ~= "number" or total <= 0 or type(received) ~= "number" then return nil end
	return math.max(0, math.min(1, received / total))
end

--- A duration as `m:ss` or `h:mm:ss`, for a search result or a playlist track.
---@param seconds number?
---@return string
function format.clock(seconds)
	if type(seconds) ~= "number" or seconds ~= seconds or seconds < 0 then return "" end
	local whole = math.floor(seconds + 0.5)
	local minutes = math.floor(whole / 60)
	local rest = whole % 60
	if minutes >= 60 then
		return string.format("%d:%02d:%02d", math.floor(minutes / 60), minutes % 60, rest)
	end
	return string.format("%d:%02d", minutes, rest)
end

--- `N singular` / `N plural`, for video counts and track counts.
---@param count number
---@param singular string
---@param plural string?
---@return string
function format.count(count, singular, plural)
	local word = count == 1 and singular or (plural or (singular .. "s"))
	return string.format("%d %s", count, word)
end

return format
