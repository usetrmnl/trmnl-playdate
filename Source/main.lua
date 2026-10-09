-- TRMNL client for Playdate.
-- Flow: setup (once per device ID) -> display -> download image -> show it.
-- A refetches, and the screen auto-advances after the server's refresh_rate.

import "CoreLibs/graphics"
import "config"
import "inflate"
import "png"
import "imageload"
import "trmnl_api"
import "spinner"

local gfx <const> = playdate.graphics
local SCREEN_W <const> = 400
local SCREEN_H <const> = 240
local STORE_NAME <const> = "trmnl"

local STATE <const> = { LOADING = 1, SETUP = 2, DISPLAY = 3, ERROR = 4 }

-- The spinner animates at ACTIVE_FPS; static screens idle at IDLE_FPS and are only
-- redrawn when their content changes.
local ACTIVE_FPS <const> = 20
local IDLE_FPS <const> = 1
-- Frames the spinner draws before a foreground fetch starts, so it is already moving
-- when Wi-Fi comes up.
local SPIN_UP_FRAMES <const> = 3

local state = STATE.LOADING
local statusLine = "Starting"
local errorText = nil
local setupNote = nil
local image = nil
local nextFetchAt = nil
local wantFetch = true
local wantBackground = false
local busy = false
local background = false
local networkReady = false
local deferred = {}
local store = nil
local setupRetried = false

local boldFont = gfx.getSystemFont(gfx.font.kVariantBold)
local normalFont = gfx.getSystemFont(gfx.font.kVariantNormal)
local spinner = Spinner.new(SCREEN_W // 2, 100, 96)
local lastFrameAt = nil
local currentFps = nil
local forceDraw = true
local drawn = {}
local loadingFrames = 0

-- Continuations from network callbacks are queued and run from playdate.update(),
-- so new connections are never opened from inside a system callback.
local function defer(fn)
	deferred[#deferred + 1] = fn
end

local function now()
	return playdate.getCurrentTimeMilliseconds()
end

local function saveStore()
	playdate.datastore.write(store, STORE_NAME)
end

-- The Playdate exposes no MAC or serial number, so each install generates its own
-- device ID once and keeps it in the datastore.
local function generateDeviceId()
	local s, ms = playdate.getSecondsSinceEpoch()
	math.randomseed(s, ms + playdate.getCurrentTimeMilliseconds())
	-- A random locally administered, unicast MAC (first byte xxxxxx10), so it can't
	-- clash with a real vendor's address. Built a byte at a time because Playdate Lua
	-- integers are 32-bit.
	local bytes = { string.format("%02X", (math.random(0, 255) & 0xFC) | 0x02) }
	for i = 2, 6 do bytes[i] = string.format("%02X", math.random(0, 255)) end
	return table.concat(bytes, ":")
end

local function loadStore()
	store = playdate.datastore.read(STORE_NAME) or {}
	store.registrations = store.registrations or {}
	-- Dropped in favour of registrations; setup recovers the key on its own.
	store.keys, store.friendlyIds = nil, nil
	if not store.deviceId then
		store.deviceId = generateDeviceId()
		saveStore()
	end
end

local function deviceId()
	return Config.deviceId or store.deviceId
end

-- A registration ({ key, friendlyId }) belongs to one server, so registrations are
-- saved per server and device ID.
local function registrationId()
	return string.format("%s:%d|%s", Config.host, Config.port, deviceId())
end

local function registration()
	return store.registrations[registrationId()]
end

local function apiKey()
	local r = registration()
	return r and r.key
end

local function friendlyId()
	local r = registration()
	return r and r.friendlyId
end

local function forgetRegistration()
	store.registrations[registrationId()] = nil
	saveStore()
end

local function scheduleIn(seconds)
	nextFetchAt = now() + math.floor(seconds * 1000)
end

local function scheduleRefresh(refreshRate)
	local s = tonumber(refreshRate) or Config.minRefresh
	s = math.max(Config.minRefresh, math.min(Config.maxRefresh, s))
	scheduleIn(s)
	print(string.format("[trmnl] next refresh in %d s", s))
end

-- Ends a fetch cycle and turns Wi-Fi off now instead of after the OS's 30 s idle timeout.
local function endCycle()
	busy = false
	playdate.network.setEnabled(false)
end

local function fail(message)
	print("[trmnl] error: " .. tostring(message))
	if background and state == STATE.DISPLAY then
		-- A failed timed refresh keeps the current screen and tries again later.
		endCycle()
		scheduleIn(Config.errorRetry)
		return
	end
	errorText = tostring(message)
	state = STATE.ERROR
	endCycle()
	scheduleIn(Config.errorRetry)
end

local function showImage(bytes)
	local t0 = now()
	local bm, err = ImageLoad.decode(bytes)
	if not bm then
		fail("Image decode failed: " .. tostring(err))
		return
	end
	image = ImageLoad.toImage(bm, SCREEN_W, SCREEN_H)
	print(string.format("[trmnl] decoded %dx%d image (%d bytes) in %d ms", bm.width, bm.height, #bytes, now() - t0))
	state = STATE.DISPLAY
	endCycle()
end

local runSetup -- forward declaration

local function fetchDisplay()
	statusLine = "Fetching screen"
	TrmnlApi.display(apiKey(), function(body, err, httpStatus)
		defer(function()
			if not body then
				fail(err)
				return
			end
			print(string.format("[trmnl] display status=%s refresh_rate=%s image_url=%s",
				tostring(body.status), tostring(body.refresh_rate),
				Config.useBase64 and "<base64>" or tostring(body.image_url)))

			if body.status == 500 and body.reset_firmware and not setupRetried then
				-- The API key is no longer valid; forget it and run setup again once.
				print("[trmnl] device not found for saved API key, re-running setup")
				setupRetried = true
				forgetRegistration()
				runSetup()
				return
			end
			if body.status == 202 then
				state = STATE.SETUP
				setupNote = nil
				endCycle()
				scheduleIn(Config.setupRetry)
				return
			end
			if body.status ~= 0 and body.status ~= 200 then
				fail(body.error or ("Display request failed (status " .. tostring(body.status) .. ")"))
				return
			end

			scheduleRefresh(body.refresh_rate)
			if Config.useBase64 then
				local bytes, b64err = TrmnlApi.base64Decode(body.image_url)
				if not bytes then
					fail(b64err)
				else
					showImage(bytes)
				end
				return
			end

			if type(body.image_url) ~= "string" or #body.image_url == 0 then
				fail("Server returned no image")
				return
			end
			statusLine = "Downloading image"
			TrmnlApi.fetchImage(body.image_url, function(bytes, fetchErr)
				defer(function()
					if not bytes then
						fail(fetchErr)
					else
						showImage(bytes)
					end
				end)
			end)
		end)
	end)
end

-- Setup failures (usually an ID that is not registered yet) stay on the setup screen
-- so the device ID remains visible, and retry on their own. The reason only goes to
-- the console; server messages would contradict the on-screen directions.
local function setupFailed(message)
	print("[trmnl] setup failed: " .. tostring(message))
	state = STATE.SETUP
	setupNote = nil
	endCycle()
	scheduleIn(Config.setupRetry)
end

runSetup = function()
	statusLine = "Setting up device"
	TrmnlApi.setup(deviceId(), function(body, err)
		defer(function()
			if not body then
				setupFailed(err)
				return
			end
			print(string.format("[trmnl] setup status=%s friendly_id=%s", tostring(body.status), tostring(body.friendly_id)))
			if body.status == 200 and type(body.api_key) == "string" then
				store.registrations[registrationId()] = { key = body.api_key, friendlyId = body.friendly_id }
				saveStore()
				setupNote = nil
				-- Registered: show progress while the first screen downloads.
				if not background then state = STATE.LOADING end
				fetchDisplay()
			else
				setupFailed(body.message or ("Setup failed (status " .. tostring(body.status) .. ")"))
			end
		end)
	end)
end

-- Without an API key the setup screen (showing the device ID) is the progress screen.
local function busyState()
	return apiKey() and STATE.LOADING or STATE.SETUP
end

-- A background cycle keeps the current screen up and swaps in the result when done.
local function beginCycle(isBackground)
	if busy then return end
	if Config.error then
		-- A broken config.json is shown instead of quietly falling back to trmnl.com.
		errorText = Config.error
		state = STATE.ERROR
		return
	end
	busy = true
	background = isBackground
	if not background then
		state = busyState()
		if state == STATE.SETUP then setupNote = "Checking registration…" end
	end
	nextFetchAt = nil
	-- Start associating with the access point right away; it can take several seconds.
	playdate.network.setEnabled(true)
	if apiKey() then
		fetchDisplay()
	else
		runSetup()
	end
end

local function requestNetwork()
	-- Blanket HTTP access: image URLs may live on a different host than the API.
	local granted = playdate.network.http.requestAccess(nil, nil, nil, "Fetch your TRMNL dashboard")
	networkReady = true
	if granted == false then
		fail("Network access was denied. Allow it in Settings and press A.")
	end
end

-- Drawing --------------------------------------------------------------------

local function drawCentered(text, y, font)
	gfx.setFont(font or normalFont)
	gfx.drawTextAligned(text, SCREEN_W // 2, y, kTextAlignment.center)
end

local function drawLoading()
	spinner:draw()
	drawCentered(statusLine .. "…", 176)
end

local function drawSetup()
	drawCentered("Register this device", 16, boldFont)
	if Config.customServer then
		drawCentered("Add this MAC address on", 64)
		drawCentered(Config.host .. ":" .. Config.port .. Config.basePath, 88)
	else
		drawCentered("BYOD license required - see trmnl.com/byod", 40)
		drawCentered("Then set this MAC address in", 72)
		drawCentered("Device Settings > Developer Perks", 96)
	end
	drawCentered(deviceId(), 124, boldFont)
	if setupNote then
		gfx.setFont(normalFont)
		gfx.drawTextInRect(setupNote, 20, 158, SCREEN_W - 40, 40, nil, "...", kTextAlignment.center)
	end
	drawCentered("Press A to check again", SCREEN_H - 30)
end

local function drawError()
	drawCentered("Something went wrong", 30, boldFont)
	gfx.setFont(normalFont)
	gfx.drawTextInRect(errorText or "Unknown error", 20, 64, SCREEN_W - 40, 120, nil, "...", kTextAlignment.center)
	drawCentered("Press A to retry", SCREEN_H - 30)
end

local function drawDisplay()
	if image then
		local w, h = image:getSize()
		image:draw((SCREEN_W - w) // 2, (SCREEN_H - h) // 2)
	end
end

-- Static screens only need redrawing when what they show has changed.
local function needsDraw()
	if forceDraw or state == STATE.LOADING then return true end
	return drawn.state ~= state or drawn.image ~= image or drawn.errorText ~= errorText
		or drawn.friendlyId ~= friendlyId() or drawn.setupNote ~= setupNote
end

local function draw()
	forceDraw = false
	drawn.state, drawn.image, drawn.errorText, drawn.friendlyId = state, image, errorText, friendlyId()
	drawn.setupNote = setupNote
	gfx.clear(gfx.kColorWhite)
	gfx.setColor(gfx.kColorBlack)
	if state == STATE.LOADING then loadingFrames = loadingFrames + 1 end
	if state == STATE.DISPLAY then
		drawDisplay()
	elseif state == STATE.SETUP then
		drawSetup()
	elseif state == STATE.ERROR then
		drawError()
	else
		drawLoading()
	end
end

-- Input and lifecycle ---------------------------------------------------------

function playdate.AButtonDown()
	if not busy then
		wantFetch = true
		wantBackground = false
		statusLine = "Refreshing"
	elseif background then
		-- A timed refresh is already running; show its progress instead of starting another.
		background = false
	else
		return
	end
	state = busyState()
	if state == STATE.SETUP then
		setupNote = "Checking registration…"
	else
		loadingFrames = 0
		-- The last frame may be a second old at the idle rate; start the spinner from rest.
		lastFrameAt = nil
		currentFps = ACTIVE_FPS
		playdate.display.setRefreshRate(ACTIVE_FPS)
	end
end

function playdate.update()
	local t = now()
	local dt = lastFrameAt and math.min((t - lastFrameAt) / 1000, 0.1) or 0
	lastFrameAt = t
	if state == STATE.LOADING then spinner:update(dt) end
	if not networkReady then requestNetwork() end

	if #deferred > 0 then
		local queue = deferred
		deferred = {}
		for _, fn in ipairs(queue) do fn() end
	end

	local spunUp = wantBackground or state ~= STATE.LOADING or loadingFrames >= SPIN_UP_FRAMES
	if wantFetch and not busy and networkReady and spunUp then
		wantFetch = false
		beginCycle(wantBackground)
		wantBackground = false
	end
	if nextFetchAt and not busy and now() >= nextFetchAt then
		nextFetchAt = nil
		wantFetch = true
		wantBackground = true
	end

	-- Stay at full rate while a foreground request is running, so network callbacks
	-- and the deferred steps that follow them are not held to one per second.
	local fps = (state == STATE.LOADING or (busy and not background)) and ACTIVE_FPS or IDLE_FPS
	if fps ~= currentFps then
		currentFps = fps
		playdate.display.setRefreshRate(fps)
	end
	if needsDraw() then draw() end
end

-- Redraw after the system menu or lock screen may have covered the display.
function playdate.gameWillResume()
	forceDraw = true
end

function playdate.deviceDidUnlock()
	forceDraw = true
end

local function setupMenu()
	local menu = playdate.getSystemMenu()
	menu:addMenuItem("forget device", function()
		forgetRegistration()
		setupRetried = false
		if not busy then wantFetch = true end
	end)
	-- Keeping the screen on is what makes this a dashboard, but it costs battery, so
	-- the user can let the Playdate auto-lock instead.
	menu:addCheckmarkMenuItem("keep awake", store.keepAwake, function(checked)
		store.keepAwake = checked
		saveStore()
		playdate.setAutoLockDisabled(checked)
	end)
end

playdate.display.setRefreshRate(ACTIVE_FPS)
currentFps = ACTIVE_FPS
Config.loadSettings()
loadStore()
if store.keepAwake == nil then store.keepAwake = true end
playdate.setAutoLockDisabled(store.keepAwake)
if not apiKey() then
	state = STATE.SETUP
	setupNote = "Checking registration…"
end
setupMenu()
