-- trmnl_api.lua : HTTP helper and TRMNL device API calls.
-- All calls are asynchronous; results are delivered through callbacks that run
-- inside the Playdate network callbacks. Callers should defer any further
-- network activity to playdate.update() (see main.lua).

TrmnlApi = {}

local MAX_READ <const> = 65536
local USER_AGENT <const> = "trmnl-playdate/" .. tostring(playdate.metadata.version)
local NETWORK_REASON <const> = "Fetch your TRMNL dashboard"

-- Splits a URL into scheme, host, port, path (path keeps the query string).
function TrmnlApi.parseUrl(url)
	if type(url) ~= "string" then return nil end
	local scheme, rest = url:match("^(%a[%w+.-]*)://(.*)$")
	if not scheme then return nil end
	scheme = scheme:lower()
	local hostPort, path = rest:match("^([^/?#]+)(.*)$")
	if not hostPort then return nil end
	local host, port = hostPort:match("^([^:]+):(%d+)$")
	if not host then host = hostPort end
	local ssl = (scheme == "https")
	port = tonumber(port) or (ssl and 443 or 80)
	if path == "" then path = "/" end
	return { scheme = scheme, host = host, port = port, ssl = ssl, path = path }
end

-- Performs a GET. cb(status, body, err, responseHeaders); status is nil when the
-- request never produced a response (network error, denied access, timeout).
function TrmnlApi.get(host, port, ssl, path, headers, cb)
	local conn = playdate.network.http.new(host, port, ssl, NETWORK_REASON)
	if not conn then
		cb(nil, nil, "Network access to " .. host .. " was denied")
		return
	end
	conn:setConnectTimeout(Config.connectTimeout)

	local chunks = {}
	local done = false

	local function drain()
		local avail = conn:getBytesAvailable()
		while avail and avail > 0 do
			local data = conn:read(math.min(avail, MAX_READ))
			if not data or #data == 0 then break end
			chunks[#chunks + 1] = data
			avail = conn:getBytesAvailable()
		end
	end

	local function finish()
		if done then return end
		done = true
		drain()
		local status = conn:getResponseStatus()
		local err = conn:getError()
		local responseHeaders = conn:getResponseHeaders()
		conn:close()
		local body = table.concat(chunks)
		if not status or status == 0 then
			cb(nil, body, err or "No response from " .. host, responseHeaders)
		else
			cb(status, body, nil, responseHeaders)
		end
	end

	conn:setRequestCallback(drain)
	conn:setRequestCompleteCallback(finish)
	conn:setConnectionClosedCallback(finish)

	local allHeaders = { ["User-Agent"] = USER_AGENT, ["Accept"] = "*/*" }
	for k, v in pairs(headers or {}) do allHeaders[k] = tostring(v) end

	print(string.format("[http] GET %s://%s:%d%s", ssl and "https" or "http", host, port, path))
	local ok, err = conn:get(path, allHeaders)
	if not ok then
		done = true
		conn:close()
		cb(nil, nil, err or "Request failed")
	end
end

local function decodeJson(body)
	if type(body) ~= "string" or #body == 0 then return nil, "Empty response" end
	local ok, result = pcall(json.decode, body)
	if not ok or type(result) ~= "table" then
		return nil, "Bad JSON: " .. body:sub(1, 80)
	end
	return result
end

-- Requests JSON from the configured TRMNL server. cb(bodyTable, err, httpStatus)
local function getJson(path, headers, cb)
	TrmnlApi.get(Config.host, Config.port, Config.ssl, Config.basePath .. path, headers, function(status, body, err)
		if not status then
			cb(nil, err, nil)
			return
		end
		local parsed, jsonErr = decodeJson(body)
		if not parsed then
			cb(nil, string.format("HTTP %d: %s", status, jsonErr), status)
			return
		end
		cb(parsed, nil, status)
	end)
end

local function deviceHeaders()
	return {
		["Width"] = Config.width,
		["Height"] = Config.height,
		["Battery-Voltage"] = string.format("%.2f", playdate.getBatteryVoltage()),
	}
end

-- GET /api/setup. cb(bodyTable, err, httpStatus)
function TrmnlApi.setup(deviceId, cb)
	local headers = deviceHeaders()
	headers["ID"] = deviceId
	getJson("/api/setup", headers, cb)
end

-- GET /api/display. cb(bodyTable, err, httpStatus)
function TrmnlApi.display(apiKey, cb)
	local headers = deviceHeaders()
	headers["Access-Token"] = apiKey
	if Config.useBase64 then headers["BASE64"] = "true" end
	getJson("/api/display", headers, cb)
end

-- Downloads an image, following redirects. cb(bytes, err)
function TrmnlApi.fetchImage(url, cb, redirects)
	redirects = redirects or 0
	local u = TrmnlApi.parseUrl(url)
	if not u then
		cb(nil, "Bad image URL: " .. tostring(url))
		return
	end
	TrmnlApi.get(u.host, u.port, u.ssl, u.path, nil, function(status, body, err, responseHeaders)
		if not status then
			cb(nil, err)
			return
		end
		if status >= 300 and status < 400 then
			local location
			for k, v in pairs(responseHeaders or {}) do
				if k:lower() == "location" then location = v end
			end
			if not location then
				cb(nil, "Redirect without Location header")
			elseif redirects >= Config.maxRedirects then
				cb(nil, "Too many redirects")
			else
				if location:sub(1, 1) == "/" then
					location = string.format("%s://%s:%d%s", u.ssl and "https" or "http", u.host, u.port, location)
				end
				TrmnlApi.fetchImage(location, cb, redirects + 1)
			end
			return
		end
		if status ~= 200 then
			cb(nil, "Image download failed with HTTP " .. status)
			return
		end
		cb(body)
	end)
end

local B64 = {}
do
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, 64 do B64[alphabet:byte(i)] = i - 1 end
	B64[("-"):byte()] = 62
	B64[("_"):byte()] = 63
end

function TrmnlApi.base64Decode(s)
	if type(s) ~= "string" then return nil, "No image data" end
	local out = {}
	local acc, nbits = 0, 0
	local bytes = {}
	local nb = 0
	for i = 1, #s do
		local v = B64[s:byte(i)]
		if v then
			acc = (acc << 6) | v
			nbits = nbits + 6
			if nbits >= 8 then
				nbits = nbits - 8
				nb = nb + 1
				bytes[nb] = (acc >> nbits) & 255
				if nb == 4096 then
					out[#out + 1] = string.char(table.unpack(bytes, 1, nb))
					nb = 0
				end
			end
		end
	end
	if nb > 0 then out[#out + 1] = string.char(table.unpack(bytes, 1, nb)) end
	local result = table.concat(out)
	if #result == 0 then return nil, "Empty base64 image" end
	return result
end
