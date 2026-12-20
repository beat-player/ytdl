-- Cropping a downloaded thumbnail to its centre square. The decision and the box are pure rules
-- in `beat-ytdl.meta`; decoding, copying the square's pixels and encoding the JPEG happen here
-- on the download worker.
local ffi = require("ffi")
local meta = require("beat-ytdl.meta")

local cover = {}

---@param src string
---@param dest string
---@return boolean cropped
function cover.square(src, dest)
	local okRequire, image = pcall(require, "image")
	if not okRequire then return false end
	---@cast image image
	local img = image.load(src, { channels = 4 })
	if img == nil then return false end
	local box = meta.cropBox(img.width, img.height, false)
	if box == nil then
		img:close()
		return false
	end
	local out = image.new(box.size, box.size, 4)
	local srcBytes = ffi.cast("uint8_t*", img.pixels)
	local dstBytes = ffi.cast("uint8_t*", out.pixels)
	local stride = box.size * 4
	for row = 0, box.size - 1 do
		ffi.copy(dstBytes + row * stride, srcBytes + ((box.y + row) * img.width + box.x) * 4, stride)
	end
	local saveOk = out:save(dest, { format = "jpg", quality = 90 })
	img:close()
	out:close()
	return saveOk == true
end

return cover
