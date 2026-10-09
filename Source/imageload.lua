-- imageload.lua : turns downloaded image bytes into a playdate.graphics.image.

ImageLoad = {}

local gfx <const> = playdate.graphics

-- Decodes PNG bytes to packed 1-bit rows. Returns bitmap or nil, err.
function ImageLoad.decode(bytes)
	if type(bytes) ~= "string" or #bytes < 8 then return nil, "Empty image" end
	if bytes:sub(1, 4) ~= "\137PNG" then return nil, "Not a PNG image" end
	return Png.decode(bytes)
end

-- Draws the bitmap into a new image no larger than maxW x maxH, subsampling by an
-- integer factor when the source is bigger (800x480 -> 400x240). Black pixels are
-- drawn as horizontal runs, which is far cheaper than per-pixel drawing.
function ImageLoad.toImage(bm, maxW, maxH)
	local scale = 1
	while bm.width > maxW * scale or bm.height > maxH * scale do scale = scale + 1 end
	local w = bm.width // scale
	local h = bm.height // scale
	local img = gfx.image.new(w, h, gfx.kColorWhite)
	local fillRect = gfx.fillRect
	local rows = bm.rows

	gfx.pushContext(img)
	gfx.setColor(gfx.kColorBlack)
	if scale == 1 then
		for y = 0, h - 1 do
			local row = rows[y + 1]
			local runStart = nil
			for bi = 1, bm.rowBytes do
				local b = row[bi]
				local base = (bi - 1) * 8
				if b == 0 then
					if runStart then
						fillRect(runStart, y, base - runStart, 1)
						runStart = nil
					end
				elseif b == 255 then
					if not runStart then runStart = base end
				else
					for k = 0, 7 do
						local x = base + k
						if ((b >> (7 - k)) & 1) == 1 then
							if not runStart then runStart = x end
						elseif runStart then
							fillRect(runStart, y, x - runStart, 1)
							runStart = nil
						end
					end
				end
			end
			if runStart then fillRect(runStart, y, w - runStart, 1) end
		end
	else
		for y = 0, h - 1 do
			local row = rows[y * scale + 1]
			local runStart = nil
			for x = 0, w - 1 do
				local sx = x * scale
				local black = ((row[(sx >> 3) + 1] >> (7 - (sx & 7))) & 1) == 1
				if black then
					if not runStart then runStart = x end
				elseif runStart then
					fillRect(runStart, y, x - runStart, 1)
					runStart = nil
				end
			end
			if runStart then fillRect(runStart, y, w - runStart, 1) end
		end
	end
	gfx.popContext()
	return img
end
