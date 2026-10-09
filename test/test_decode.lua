-- Offline test for the image decoders using stock Lua (5.4+).
-- Usage: lua test/test_decode.lua <image.png> [out.pbm]
-- Prints dimensions, decode time and black-pixel count; optionally writes a P4 PBM.

local root = arg[0]:match("^(.*)/test/[^/]+$") or "."
dofile(root .. "/Source/inflate.lua")
dofile(root .. "/Source/png.lua")

local path = assert(arg[1], "usage: lua test/test_decode.lua <image.png> [out.pbm]")
local f = assert(io.open(path, "rb"))
local data = f:read("a")
f:close()

local t0 = os.clock()
local bm, err = Png.decode(data)
local elapsed = os.clock() - t0
if not bm then
	print("decode failed: " .. tostring(err))
	os.exit(1)
end

local POPCOUNT = {}
for i = 0, 255 do
	local c, v = 0, i
	while v > 0 do
		c = c + (v & 1)
		v = v >> 1
	end
	POPCOUNT[i] = c
end

local black = 0
for y = 1, bm.height do
	local row = bm.rows[y]
	assert(#row == bm.rowBytes, "row " .. y .. " has " .. #row .. " bytes")
	for i = 1, bm.rowBytes do black = black + POPCOUNT[row[i]] end
end

print(string.format("%s: %dx%d, %d black of %d pixels (%.1f%%), decoded in %.3f s",
	path, bm.width, bm.height, black, bm.width * bm.height, 100 * black / (bm.width * bm.height), elapsed))

if arg[2] then
	local out = assert(io.open(arg[2], "wb"))
	out:write(string.format("P4\n%d %d\n", bm.width, bm.height))
	for y = 1, bm.height do
		out:write(string.char(table.unpack(bm.rows[y])))
	end
	out:close()
	print("wrote " .. arg[2])
end
