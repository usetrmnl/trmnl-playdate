-- spinner.lua : the TRMNL logo mark (seven rectangles) as a loading spinner.
-- The rectangles rotate around the center; every few seconds they pulse outward
-- quickly and then slide back in.

Spinner = {}
Spinner.__index = Spinner

local gfx <const> = playdate.graphics

-- Geometry derived from the brand logo, as fractions of the mark's bounding size.
local COUNT <const> = 7
local RADIUS <const> = 0.33    -- distance from center to each rectangle's center
local RECT_W <const> = 0.277   -- rectangle long side
local RECT_H <const> = 0.137   -- rectangle short side
local TILT <const> = 135       -- rectangle orientation relative to its spoke (degrees)
local START_ANGLE <const> = -112

local SPIN_SPEED <const> = 90    -- degrees per second
local PULSE_EVERY <const> = 2.0  -- seconds between pulses
local PULSE_OUT <const> = 0.5   -- seconds to reach full extension
local PULSE_BACK <const> = 1.2   -- seconds to slide back to the center
local PULSE_MAX <const> = 1.5    -- radius multiplier at full extension

function Spinner.new(cx, cy, size)
	local self = setmetatable({}, Spinner)
	self.cx, self.cy, self.size = cx, cy, size
	self.angle = 0
	self.radiusScale = 1
	self.pulseClock = PULSE_EVERY - 0.6 -- first pulse comes soon after showing
	self.pulseT = nil
	return self
end

function Spinner:update(dt)
	self.angle = (self.angle + SPIN_SPEED * dt) % 360
	if not self.pulseT then
		self.pulseClock = self.pulseClock + dt
		if self.pulseClock >= PULSE_EVERY then
			self.pulseClock = 0
			self.pulseT = 0
		end
	else
		self.pulseT = self.pulseT + dt
		local t = self.pulseT
		if t < PULSE_OUT then
			local p = t / PULSE_OUT
			p = 1 - (1 - p) ^ 3 -- ease out: fast start
			self.radiusScale = 1 + (PULSE_MAX - 1) * p
		elseif t < PULSE_OUT + PULSE_BACK then
			local p = (t - PULSE_OUT) / PULSE_BACK
			p = p * p * (3 - 2 * p) -- smoothstep back to rest
			self.radiusScale = PULSE_MAX - (PULSE_MAX - 1) * p
		else
			self.radiusScale = 1
			self.pulseT = nil
		end
	end
end

function Spinner:draw()
	local r = self.size * RADIUS * self.radiusScale
	local hw, hh = self.size * RECT_W / 2, self.size * RECT_H / 2
	gfx.setColor(gfx.kColorBlack)
	for i = 0, COUNT - 1 do
		local spoke = math.rad(START_ANGLE + self.angle + i * 360 / COUNT)
		local px = self.cx + r * math.cos(spoke)
		local py = self.cy + r * math.sin(spoke)
		local o = spoke + math.rad(TILT)
		local c, s = math.cos(o), math.sin(o)
		gfx.fillPolygon(
			px + (-hw * c + hh * s), py + (-hw * s - hh * c),
			px + (hw * c + hh * s), py + (hw * s - hh * c),
			px + (hw * c - hh * s), py + (hw * s + hh * c),
			px + (-hw * c - hh * s), py + (-hw * s + hh * c)
		)
	end
end
