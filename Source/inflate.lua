-- inflate.lua : pure-Lua zlib / DEFLATE decoder (RFC 1950 / RFC 1951).
-- No Playdate dependencies, so it also runs under stock Lua for tests.
-- Defines the global table `Inflate`.

Inflate = {}

local sbyte, schar, tconcat, tunpack = string.byte, string.char, table.concat, table.unpack

local LENGTH_BASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LENGTH_EXTRA = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DIST_BASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DIST_EXTRA = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

-- Builds a direct lookup table for a canonical Huffman code.
-- `lengths` is indexed 0..n-1 with the code length of each symbol (0 = unused).
-- The table is indexed by the next `maxLen` stream bits (LSB first) and holds sym * 16 + len.
local function buildTable(lengths, n)
	local blCount = {}
	for i = 0, 15 do blCount[i] = 0 end
	local maxLen = 0
	for i = 0, n - 1 do
		local l = lengths[i] or 0
		if l > 0 then
			blCount[l] = blCount[l] + 1
			if l > maxLen then maxLen = l end
		end
	end
	local tbl = {}
	if maxLen == 0 then
		return { tbl = tbl, maxLen = 1, mask = 1 }
	end
	local nextCode = {}
	local code = 0
	for bits = 1, maxLen do
		code = (code + blCount[bits - 1]) << 1
		nextCode[bits] = code
	end
	local size = 1 << maxLen
	for sym = 0, n - 1 do
		local l = lengths[sym] or 0
		if l > 0 then
			local c = nextCode[l]
			nextCode[l] = c + 1
			local r = 0
			for _ = 1, l do
				r = (r << 1) | (c & 1)
				c = c >> 1
			end
			local entry = (sym << 4) | l
			local step = 1 << l
			for idx = r, size - 1, step do tbl[idx] = entry end
		end
	end
	return { tbl = tbl, maxLen = maxLen, mask = size - 1 }
end

local fixedLit, fixedDist
local function fixedTables()
	if not fixedLit then
		local lengths = {}
		for i = 0, 143 do lengths[i] = 8 end
		for i = 144, 255 do lengths[i] = 9 end
		for i = 256, 279 do lengths[i] = 7 end
		for i = 280, 287 do lengths[i] = 8 end
		fixedLit = buildTable(lengths, 288)
		local dl = {}
		for i = 0, 29 do dl[i] = 5 end
		fixedDist = buildTable(dl, 30)
	end
	return fixedLit, fixedDist
end

-- Decompresses `src` (a zlib stream, or raw DEFLATE when `raw` is true).
-- Returns a table of byte values (0-255) indexed 1..count, and count.
-- On error returns nil and a message.
function Inflate.inflateToBytes(src, raw)
	local n = #src
	local pos = 1 -- next source byte to load into the bit buffer
	local buf, cnt = 0, 0

	if not raw then
		local cmf, flg = sbyte(src, 1, 2)
		if not cmf or not flg or (cmf & 0x0F) ~= 8 or ((cmf << 8) | flg) % 31 ~= 0 then
			return nil, "bad zlib header"
		end
		if (flg & 0x20) ~= 0 then return nil, "zlib preset dictionary unsupported" end
		pos = 3
	end

	local function need(k)
		while cnt < k do
			if pos > n + 8 then error("unexpected end of compressed data") end
			local b = sbyte(src, pos) or 0
			pos = pos + 1
			buf = buf | (b << cnt)
			cnt = cnt + 8
		end
	end

	local function bits(k)
		if k == 0 then return 0 end
		need(k)
		local v = buf & ((1 << k) - 1)
		buf = buf >> k
		cnt = cnt - k
		return v
	end

	local function decode(h)
		need(h.maxLen)
		local e = h.tbl[buf & h.mask]
		if not e then error("invalid Huffman code") end
		local l = e & 15
		buf = buf >> l
		cnt = cnt - l
		return e >> 4
	end

	local function readDynamic()
		local hlit = bits(5) + 257
		local hdist = bits(5) + 1
		local hclen = bits(4) + 4
		local cl = {}
		for i = 0, 18 do cl[i] = 0 end
		for i = 1, hclen do cl[CL_ORDER[i]] = bits(3) end
		local clTable = buildTable(cl, 19)
		local lengths = {}
		local i = 0
		local total = hlit + hdist
		while i < total do
			local sym = decode(clTable)
			if sym < 16 then
				lengths[i] = sym
				i = i + 1
			else
				local rep, val
				if sym == 16 then
					if i == 0 then error("repeat with no previous code length") end
					val = lengths[i - 1]
					rep = 3 + bits(2)
				elseif sym == 17 then
					val = 0
					rep = 3 + bits(3)
				else
					val = 0
					rep = 11 + bits(7)
				end
				if i + rep > total then error("code length repeat overflows") end
				for _ = 1, rep do
					lengths[i] = val
					i = i + 1
				end
			end
		end
		local litLengths, distLengths = {}, {}
		for j = 0, hlit - 1 do litLengths[j] = lengths[j] end
		for j = 0, hdist - 1 do distLengths[j] = lengths[hlit + j] end
		return buildTable(litLengths, hlit), buildTable(distLengths, hdist)
	end

	local out, on = {}, 0

	local function run()
		local final
		repeat
			final = bits(1)
			local btype = bits(2)
			if btype == 0 then
				local drop = cnt & 7
				buf = buf >> drop
				cnt = cnt - drop
				local len = bits(16)
				local nlen = bits(16)
				if len ~= ((~nlen) & 0xFFFF) then error("stored block length mismatch") end
				for _ = 1, len do
					on = on + 1
					out[on] = bits(8)
				end
			elseif btype == 1 or btype == 2 then
				local lit, dist
				if btype == 1 then
					lit, dist = fixedTables()
				else
					lit, dist = readDynamic()
				end
				while true do
					local sym = decode(lit)
					if sym < 256 then
						on = on + 1
						out[on] = sym
					elseif sym == 256 then
						break
					else
						local li = sym - 256
						if li > 29 then error("invalid length code") end
						local len = LENGTH_BASE[li] + bits(LENGTH_EXTRA[li])
						local di = decode(dist) + 1
						if di > 30 then error("invalid distance code") end
						local d = DIST_BASE[di] + bits(DIST_EXTRA[di])
						if d > on then error("distance too far back") end
						local from = on - d
						for i = 1, len do out[on + i] = out[from + i] end
						on = on + len
					end
				end
			else
				error("invalid block type")
			end
		until final == 1
	end

	local ok, err = pcall(run)
	if not ok then return nil, tostring(err) end
	return out, on
end

-- Converts a byte table (as returned by inflateToBytes) to a string.
function Inflate.bytesToString(bytes, count)
	local parts = {}
	local i = 1
	while i <= count do
		local j = i + 4095
		if j > count then j = count end
		parts[#parts + 1] = schar(tunpack(bytes, i, j))
		i = j + 1
	end
	return tconcat(parts)
end

-- Decompresses `src` and returns the result as a string, or nil and an error.
function Inflate.inflate(src, raw)
	local bytes, count = Inflate.inflateToBytes(src, raw)
	if not bytes then return nil, count end
	return Inflate.bytesToString(bytes, count)
end
