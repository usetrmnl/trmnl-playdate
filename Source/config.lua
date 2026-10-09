-- config.lua : edit these values before building.

Config = {
	-- TRMNL device ID / MAC address, sent as the `ID` header to /api/setup. Leave nil
	-- to use the ID generated on first launch (a random MAC, kept in the datastore);
	-- set it to reuse an ID that is already attached to your account.
	deviceId = nil,

	-- TRMNL server. Point at a local core server for development, e.g.
	-- host = "192.168.1.20", port = 3000, ssl = false
	host = "trmnl.com",
	port = 443,
	ssl = true,

	-- Screen size reported to the server (the hidden `playdate` device model is 400x240).
	width = 400,
	height = 240,

	-- When true, /api/display returns the image bytes inline (base64) instead of a URL,
	-- so the Playdate never has to contact the image host directly.
	useBase64 = false,

	-- Networking.
	maxRedirects = 3,
	connectTimeout = 10, -- seconds

	-- Refresh timing (seconds). refresh_rate from the server is clamped to this range.
	minRefresh = 30,
	maxRefresh = 3600,
	setupRetry = 30, -- while the device is not yet claimed
	errorRetry = 60, -- after a failed fetch
}

-- Optional settings from config.json in the app's data folder (Data/<bundle ID>/ on
-- the Playdate), so users can change them without rebuilding:
--   { "server": "http://192.168.1.20:2300" }
-- The URL may include a path prefix (https://example.com/trmnl). Called from main.lua
-- once all modules are loaded; on a bad file, Config.error says why.
Config.customServer = false
Config.basePath = ""

function Config.loadSettings()
	local settings = playdate.datastore.read("config")
	if settings == nil then
		if playdate.file.exists("config.json") then
			Config.error = "config.json is not valid JSON. Fix it and restart the app."
		end
		return
	end
	local server = type(settings) == "table" and settings.server
	if server == nil then return end
	local u = TrmnlApi.parseUrl(server)
	if not u or (u.scheme ~= "http" and u.scheme ~= "https") or u.path:find("[?#]") then
		Config.error = "config.json: \"server\" must be a URL like http://192.168.1.20:2300. Fix it and restart the app."
		return
	end
	Config.host, Config.port, Config.ssl = u.host, u.port, u.ssl
	Config.basePath = u.path:gsub("/+$", "")
	Config.customServer = true
	print(string.format("[trmnl] server from config.json: %s", server))
end
