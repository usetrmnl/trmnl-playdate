-- png.lua : minimal PNG decoder producing packed 1-bit rows (1 = black).
-- Supports non-interlaced images with color types 0 (gray) and 3 (palette) at
-- bit depths 1/2/4/8, and color types 2/4/6 at 8 bits. Requires `Inflate`.
-- Defines the global table `Png`.

Png = {}

local sbyte = string.byte
local SIGNATURE = "\137PNG\r\n\26\n"
local CHANNELS = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }

local function u32be(s, i)
	local a, b, c, d = sbyte(s, i, i + 3)
	return (a << 24) | (b << 16) | (c << 8) | d
end

local function luminance(r, g, b)
	return (r * 299 + g * 587 + b * 114) // 1000
end

-- Returns { width, height, rowBytes, rows } where rows[y] (1-based, top-down)
-- is a table of `rowBytes` byte values, MSB first, bit set = black pixel.
-- On failure returns nil and an error message.
function Png.decode(data)
	if data:sub(1, 8) ~= SIGNATURE then return nil, "not a PNG file" end
	local n = #data
	local pos = 9
	local width, height, depth, colorType, interlace
	local palette
	local idat = {}
	while pos + 7 <= n do
		local len = u32be(data, pos)
		local typ = data:sub(pos + 4, pos + 7)
		local cs = pos + 8
		if typ == "IHDR" then
			width, height = u32be(data, cs), u32be(data, cs + 4)
			local d, ct, _, _, il = sbyte(data, cs + 8, cs + 12)
			depth, colorType, interlace = d, ct, il
		elseif typ == "PLTE" then
			palette = {}
			for i = 0, len // 3 - 1 do
				local r, g, b = sbyte(data, cs + i * 3, cs + i * 3 + 2)
				palette[i] = luminance(r, g, b)
			end
		elseif typ == "IDAT" then
			idat[#idat + 1] = data:sub(cs, cs + len - 1)
		elseif typ == "IEND" then
			break
		end
		pos = cs + len + 4
	end

	if not width then return nil, "PNG is missing IHDR" end
	if interlace ~= 0 then return nil, "interlaced PNG is not supported" end
	local channels = CHANNELS[colorType]
	if not channels then return nil, "unsupported PNG color type " .. tostring(colorType) end
	local subByte = (colorType == 0 or colorType == 3) and (depth == 1 or depth == 2 or depth == 4)
	if depth ~= 8 and not subByte then return nil, "unsupported PNG bit depth " .. tostring(depth) end
	if colorType == 3 and not palette then return nil, "PNG is missing PLTE" end
	if #idat == 0 then return nil, "PNG has no image data" end

	local bitsPerPixel = channels * depth
	local bpp = bitsPerPixel // 8
	if bpp < 1 then bpp = 1 end
	local rowBytes = (width * bitsPerPixel + 7) // 8
	local stride = rowBytes + 1

	local raw, rawLen = Inflate.inflateToBytes(table.concat(idat))
	if not raw then return nil, "inflate failed: " .. tostring(rawLen) end
	if rawLen < stride * height then return nil, "PNG image data is truncated" end

	-- Undo the per-row filters in place. Pixel byte i (1..rowBytes) of row y is raw[rs + i].
	for y = 0, height - 1 do
		local off = y * stride
		local ft = raw[off + 1]
		local rs = off + 1
		local ps = rs - stride
		if ft == 1 then
			for i = bpp + 1, rowBytes do
				raw[rs + i] = (raw[rs + i] + raw[rs + i - bpp]) & 255
			end
		elseif ft == 2 then
			if y > 0 then
				for i = 1, rowBytes do
					raw[rs + i] = (raw[rs + i] + raw[ps + i]) & 255
				end
			end
		elseif ft == 3 then
			for i = 1, rowBytes do
				local a = (i > bpp) and raw[rs + i - bpp] or 0
				local b = (y > 0) and raw[ps + i] or 0
				raw[rs + i] = (raw[rs + i] + ((a + b) >> 1)) & 255
			end
		elseif ft == 4 then
			for i = 1, rowBytes do
				local a = (i > bpp) and raw[rs + i - bpp] or 0
				local b = (y > 0) and raw[ps + i] or 0
				local c = (i > bpp and y > 0) and raw[ps + i - bpp] or 0
				local p = a + b - c
				local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)
				local pred
				if pa <= pb and pa <= pc then
					pred = a
				elseif pb <= pc then
					pred = b
				else
					pred = c
				end
				raw[rs + i] = (raw[rs + i] + pred) & 255
			end
		elseif ft ~= 0 then
			return nil, "bad PNG filter type " .. tostring(ft) .. " on row " .. y
		end
	end

	local outRowBytes = (width + 7) // 8
	local lastMask = 255
	local validBits = width % 8
	if validBits ~= 0 then lastMask = (0xFF << (8 - validBits)) & 0xFF end
	local rows = {}

	if depth == 1 then
		-- Already packed 1-bit. Decide which bit value is black and normalise to 1 = black.
		local lum0 = (colorType == 3) and palette[0] or 0
		local lum1 = (colorType == 3) and (palette[1] or 255) or 255
		local invert = lum0 < lum1
		for y = 0, height - 1 do
			local rs = y * stride + 1
			local row = {}
			if invert then
				for i = 1, rowBytes do row[i] = (~raw[rs + i]) & 255 end
			else
				for i = 1, rowBytes do row[i] = raw[rs + i] end
			end
			row[rowBytes] = row[rowBytes] & lastMask
			rows[y + 1] = row
		end
	else
		local maxVal = (1 << depth) - 1
		for y = 0, height - 1 do
			local rs = y * stride + 1
			local row = {}
			for i = 1, outRowBytes do row[i] = 0 end
			for x = 0, width - 1 do
				local lum
				if colorType == 2 then
					local r, g, b = raw[rs + x * 3 + 1], raw[rs + x * 3 + 2], raw[rs + x * 3 + 3]
					lum = luminance(r, g, b)
				elseif colorType == 6 then
					local r, g, b = raw[rs + x * 4 + 1], raw[rs + x * 4 + 2], raw[rs + x * 4 + 3]
					lum = luminance(r, g, b)
				elseif colorType == 4 then
					lum = raw[rs + x * 2 + 1]
				else
					local v
					if depth == 8 then
						v = raw[rs + x + 1]
					else
						local bitPos = x * depth
						local shift = 8 - depth - (bitPos & 7)
						v = (raw[rs + (bitPos >> 3) + 1] >> shift) & maxVal
					end
					if colorType == 3 then
						lum = palette[v] or 0
					else
						lum = v * 255 // maxVal
					end
				end
				if lum < 128 then
					local bi = (x >> 3) + 1
					row[bi] = row[bi] | (0x80 >> (x & 7))
				end
			end
			rows[y + 1] = row
		end
	end

	return { width = width, height = height, rowBytes = outRowBytes, rows = rows }
end
