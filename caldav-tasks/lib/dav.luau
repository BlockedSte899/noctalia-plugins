--!nonstrict
local xml = require("./xml.luau")
local M = {}
local DAV = "DAV:"
local CAL = "urn:ietf:params:xml:ns:caldav"
local NS = 'xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"'
local INFO = "<d:resourcetype/><d:displayname/><c:supported-calendar-component-set/><d:current-user-privilege-set/>"
local DISCOVERY = INFO .. "<d:current-user-principal/><c:calendar-home-set/>"

local function trim(value)
	return (value:match("^%s*(.-)%s*$"))
end

local function safePath(path)
	local lower = path:lower()
	if path:find("[\\%s%z%c?#]") or lower:find("%%2f") or lower:find("%%5c") or lower:find("%%00") or lower:find("%%25") then
		return false
	end
	for segment in path:gmatch("[^/]+") do
		local decoded = segment:lower():gsub("%%2e", ".")
		if decoded == "." or decoded == ".." then
			return false
		end
	end
	return not path:find("//", 1, true)
end

local function urlParts(url)
	local scheme, host, path = url:match("^(https?)://([^/]+)(.*)$")
	if not scheme or not host or host:find("[%s%c@\\?#%%]") or not safePath(path) then
		return nil
	end
	host = host:lower()
	local hostname, port = host:match("^(%[[%x:%.]+%]):?(%d*)$")
	if not hostname then
		hostname, port = host:match("^([%w%.%-]+):?(%d*)$")
	end
	if not hostname or (port ~= "" and (tonumber(port) < 1 or tonumber(port) > 65535)) then
		return nil
	end
	if scheme == "http" and hostname ~= "127.0.0.1" and hostname ~= "[::1]" and hostname ~= "localhost" then
		return nil
	end
	if (scheme == "https" and port == "443") or (scheme == "http" and port == "80") then
		host = hostname
	end
	return scheme .. "://" .. host, path ~= "" and path or "/"
end

function M.url(url)
	local origin, path = urlParts(trim(url))
	return origin and (origin .. path) or nil
end

function M.resolve(base, href)
	local origin, basePath = urlParts(base)
	href = trim(href)
	if not origin or href == "" or href:sub(1, 2) == "//" then
		return nil
	end
	if href:find(":", 1, true) and href:sub(1, 1) ~= "/" then
		local target, path = urlParts(href)
		return target == origin and origin .. path or nil
	elseif not safePath(href) then
		return nil
	elseif href:sub(1, 1) == "/" then
		return origin .. href
	else
		return origin .. basePath:match("^(.*[/])") .. href
	end
end

function M.collection(url)
	return url:sub(-1) == "/" and url or (url .. "/")
end

local function etag(value)
	local inner = value and value:match('^"([^"]*)"$')
	if inner and not inner:find("[%s%c]") then
		return value
	end
	return nil -- only strong ETags meet If-Match's comparison rules
end

local function status(node)
	return tonumber((xml.text(node) or ""):match("HTTP/%S+%s+(%d%d%d)"))
end

local function responses(raw, checkpoint)
	local root = xml.parse(raw, checkpoint)
	if not root or root.name ~= "multistatus" or root.ns ~= DAV then
		return nil
	end
	local result = {}
	for _, response in ipairs(root.children) do
		if checkpoint then
			checkpoint()
		end
		if response.name ~= "response" or response.ns ~= DAV then
			continue
		end
		local href = xml.text(xml.child(response, DAV, "href"))
		if not href or trim(href) == "" then
			return nil
		end
		local directStatus = xml.child(response, DAV, "status")
		local entry = { href = href, props = {}, status = status(directStatus) }
		if directStatus and not entry.status then
			return nil
		end
		for _, propstat in ipairs(response.children) do
			if propstat.name == "propstat" and propstat.ns == DAV then
				local code = status(xml.child(propstat, DAV, "status"))
				local prop = xml.child(propstat, DAV, "prop")
				if not code or not prop then
					return nil
				elseif code >= 200 and code < 300 then
					for _, node in ipairs(prop.children) do
						entry.props[node.ns .. "\n" .. node.name] = node
					end
				end
			end
		end
		table.insert(result, entry)
	end
	return result
end

local function prop(row, ns, name)
	return row.props[ns .. "\n" .. name]
end

local function link(base, row, ns, name)
	local value = xml.text(xml.child(prop(row, ns, name), DAV, "href"))
	return value and M.resolve(base, value) or nil
end

local function collection(base, row)
	if not xml.child(prop(row, DAV, "resourcetype"), CAL, "calendar") then
		return nil
	end
	local url = M.resolve(base, row.href)
	if not url then
		return nil
	end
	local components = prop(row, CAL, "supported-calendar-component-set")
	if components then
		local todo = false
		for _, item in ipairs(components.children) do
			if item.name == "comp" and item.ns == CAL and (item.attrs.name or ""):upper() == "VTODO" then
				todo = true
			end
		end
		if not todo then
			return nil
		end
	end
	local privilege = prop(row, DAV, "current-user-privilege-set")
	local writable = privilege == nil
	for _, item in ipairs(privilege and privilege.children or {}) do
		if item.ns == DAV and item.name == "privilege"
			and (xml.child(item, DAV, "write") or xml.child(item, DAV, "all") or xml.child(item, DAV, "write-content")
				or xml.child(item, DAV, "bind"))
		then
			writable = true
		end
	end
	url = M.collection(url)
	return {
		url = url,
		name = xml.text(prop(row, DAV, "displayname")) or (url:match("/([^/]+)/$") or url),
		writable = writable,
	}
end

local function httpError(statusCode)
	if statusCode == 401 then
		return "auth"
	elseif statusCode == 403 then
		return "forbidden"
	elseif statusCode >= 300 and statusCode < 400 then
		return "redirect"
	elseif statusCode == 0 then
		return "network"
	end
	return "http"
end

-- The request adapter calls back with (status, body); it can run parsing in a
-- scheduled coroutine without changing the transport or test fixtures.
function M.client(request, checkpoint)
	local client = {}

	local function query(method, url, depth, body, cb)
		request(method, url, { 'Content-Type: application/xml; charset=utf-8', "Depth: " .. depth }, body, function(code, text)
			if code ~= 207 then
				cb(nil, httpError(code), code)
				return
			end
			local rows = responses(text, checkpoint)
			if not rows then
				cb(nil, "response", code)
			else
				cb(rows)
			end
		end)
	end

	local function find(url, depth, props, cb)
		query("PROPFIND", url, depth, "<d:propfind " .. NS .. "><d:prop>" .. props .. "</d:prop></d:propfind>", cb)
	end

	function client.discover(start, exact, cb)
		local function list(home)
			find(M.collection(home), "1", INFO, function(rows, err, code)
				if not rows then
					cb(nil, err, code)
					return
				end
				local all, seen = {}, {}
				for _, item in ipairs(rows) do
					local info = collection(home, item)
					if info and not seen[info.url] then
						seen[info.url] = true
						table.insert(all, info)
					end
				end
				table.sort(all, function(a, b)
					return if a.name == b.name then a.url < b.url else a.name < b.name
				end)
				cb(all)
			end)
		end
		find(start, "0", DISCOVERY, function(rows, err, code)
			if not rows then
				cb(nil, err, code)
				return
			end
			local principal, home, direct
			for _, item in ipairs(rows) do
				direct = direct or collection(start, item)
				home = home or link(start, item, CAL, "calendar-home-set")
				principal = principal or link(start, item, DAV, "current-user-principal")
			end
			if direct then
				cb({ direct })
			elseif exact then
				cb({})
			elseif home then
				list(home)
			elseif principal and M.collection(principal) ~= M.collection(start) then
				find(M.collection(principal), "0", "<c:calendar-home-set/>", function(principalRows, principalError, principalCode)
					if not principalRows then
						cb(nil, principalError, principalCode)
						return
					end
					for _, item in ipairs(principalRows) do
						local found = link(principal, item, CAL, "calendar-home-set")
						if found then
							list(found)
							return
						end
					end
					list(principal)
				end)
			else
				list(start)
			end
		end)
	end

	local function unpack(rows, base, cb)
		local results, seen = {}, {}
		for _, item in ipairs(rows) do
			if checkpoint then
				checkpoint()
			end
			local url = M.resolve(base, item.href)
			local child = url and url:sub(1, #base) == base and url:sub(#base + 1)
			local data = xml.text(prop(item, CAL, "calendar-data"))
			if url == base and not data and not item.status then
				continue
			elseif not child or child == "" or child:find("/", 1, true) or not data or seen[url]
				or (item.status and (item.status < 200 or item.status >= 300))
			then
				cb(nil, "response")
				return
			end
			seen[url] = true
			table.insert(results, { url = url, etag = etag(xml.text(prop(item, DAV, "getetag"))), raw = data })
		end
		cb(results)
	end

	function client.fetch(base, cb)
		local body = "<c:calendar-query " .. NS .. "><d:prop><d:getetag/><c:calendar-data/></d:prop>"
			.. '<c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VTODO"/></c:comp-filter></c:filter>'
			.. "</c:calendar-query>"
		query("REPORT", base, "1", body, function(rows, err, code)
			if not rows then
				cb(nil, err, code)
			else
				unpack(rows, base, cb)
			end
		end)
	end

	function client.getOne(base, url, cb)
		local _, path = urlParts(url)
		local body = "<c:calendar-multiget " .. NS .. "><d:prop><d:getetag/><c:calendar-data/></d:prop>"
			.. "<d:href>" .. xml.escape(path) .. "</d:href></c:calendar-multiget>"
		query("REPORT", base, "1", body, function(rows, err, code)
			if not rows then
				cb(nil, err, code)
			else
				unpack(rows, base, function(raw)
					local first = raw and raw[1]
					cb(first and first.url == url and first or nil)
				end)
			end
		end)
	end

	local function mutation(method, url, headers, body, cb)
		request(method, url, headers, body, function(code)
			if code == 200 or code == 201 or code == 204 then
				cb(true)
			else
				cb(false, (code == 412 or code == 409 or code == 404) and "conflict" or httpError(code), code)
			end
		end)
	end

	function client.put(url, tag, content, cb)
		mutation("PUT", url, { "Content-Type: text/calendar; charset=utf-8", tag and ("If-Match: " .. tag) or "If-None-Match: *" }, content, cb)
	end

	function client.remove(url, tag, cb)
		if tag then
			mutation("DELETE", url, { "If-Match: " .. tag }, nil, cb)
		else
			cb(false, "conflict")
		end
	end

	return client
end

return M
