--!nonstrict
local dav = require("./lib/dav.luau")
local day = require("./lib/day.luau")
local ical = require("./lib/ical.luau")
local recur = require("./lib/repeat.luau")
local shared = require("./lib/shared.luau")
local tasks = require("./lib/tasks.luau")

local IDLE, ACTIVE = 2000, 40
local cfg, selected, choices, records = {}, nil, {}, {}
local generation, nextSync, failures, uidCount = 0, 0, 0, 0
local status, work, sliceEnd = { phase = "setup" }, nil, 0

local function publish(phase, err, code)
	status = {
		phase = phase,
		error = err,
		code = code,
		choices = choices,
		name = selected and selected.name,
		writable = selected and selected.writable,
	}
	noctalia.state.set(shared.status, status)
end

local function resetSnapshot()
	records = {}
	noctalia.state.set(shared.snapshot, { tasks = {} })
end

local function recordResult(cmd, ok, err, code, date)
	if cmd and cmd.token then
		noctalia.state.set(shared.result, { token = cmd.token, ok = ok, error = err, code = code, date = date })
	end
end

local function checkpoint()
	if os.clock() >= sliceEnd then
		coroutine.yield()
	end
end

local function runWork()
	if not work then
		return
	end
	local current = work
	sliceEnd = os.clock() + 0.004
	local ok = coroutine.resume(current)
	if work == current and (not ok or coroutine.status(current) == "dead") then
		work = nil
		noctalia.setUpdateInterval(IDLE)
	end
	if not ok then
		nextSync = os.time() + 30
		publish("error", "internal")
		noctalia.log("caldav-tasks: sync worker stopped unexpectedly")
	end
end

local function schedule(fn)
	work = coroutine.create(fn)
	noctalia.setUpdateInterval(ACTIVE)
end

local function connection(cb)
	local version = generation
	local info = noctalia.fileInfo(cfg.password)
	if not info or info.isDir or info.size < 1 or info.size > 65536 then
		cb(nil, "password")
		return
	end
	local accepted = noctalia.readFileAsync(cfg.password, function(content)
		if version ~= generation then
			return
		end
		local password = content and content:gsub("\r?\n$", "", 1)
		if not password or #password == 0 or #password > 65536 or password:find("[%z\r\n]") then
			cb(nil, "password")
			return
		end
		local username = cfg.username
		cb(dav.client(function(method, url, headers, body, done)
			local queued = noctalia.http({
				method = method, url = url, headers = headers, body = body,
				basic_username = username, basic_password = password,
				follow_redirects = false, allow_insecure_tls = false,
			}, function(response)
				if version == generation then
					schedule(function()
						done(tonumber(response.status) or 0, response.body)
					end)
				end
			end)
			if not queued then
				schedule(function()
					done(0)
				end)
			end
		end, checkpoint))
	end)
	if not accepted then
		cb(nil, "password")
	end
end

local function syncError(err, code)
	failures += 1
	nextSync = os.time() + math.min(cfg.interval, 15 * 2 ^ math.min(failures, 5))
	publish("error", err, code)
end

local function getTasks(client)
	client.fetch(selected.url, function(resources, err, code)
		if not resources then
			syncError(err, code)
			return
		end
		local fresh, list, skipped = {}, {}, 0
		for _, resource in ipairs(resources) do
			checkpoint()
			local doc = ical.parse(resource.raw)
			local task = doc and tasks.read(doc, resource.url, resource.etag)
			if task then
				if (not task.base or not task.base.start) and #task.overrides == 0 then
					skipped += 1
				end
				fresh[resource.url] = resource
				table.insert(list, task)
			else
				skipped += 1
			end
		end
		records = fresh
		noctalia.state.set(shared.snapshot, { tasks = list, url = selected.url, skipped = skipped })
		nextSync, failures = os.time() + cfg.interval, 0
		publish("ready")
	end)
end

local function remember(selection)
	local dir = noctalia.pluginDataDir()
	if not dir then
		return
	end
	local data = noctalia.json.encode({ origin = cfg.server, user = cfg.username, url = selection.url })
	if data and noctalia.writeFile(dir .. "/list.tmp", data) then
		noctalia.renameFile(dir .. "/list.tmp", dir .. "/list.json")
	end
end

local function remembered()
	local dir = noctalia.pluginDataDir()
	local raw = dir and noctalia.readFile(dir .. "/list.json")
	local data = raw and noctalia.json.decode(raw)
	return type(data) == "table" and data.origin == cfg.server and data.user == cfg.username and data.url or nil
end

local function sync(rediscover)
	if cfg.error then
		publish("setup", cfg.error)
		return
	end
	publish("syncing")
	connection(function(client, err)
		if not client then
			syncError(err)
		elseif selected and not rediscover then
			getTasks(client)
		else
			client.discover(cfg.exact or cfg.server, cfg.exact ~= nil, function(found, discoveryError, code)
				if not found then
					syncError(discoveryError, code)
					return
				end
				local preferred = selected and selected.url or remembered()
				local choice = if #found == 1 then found[1] else nil
				for _, item in ipairs(found) do
					if item.url == preferred then
						choice = item
					end
				end
				if not choice or (selected and selected.url ~= choice.url) then
					resetSnapshot()
				end
				selected, choices = choice, found
				if choice then
					getTasks(client)
				else
					nextSync = os.time() + cfg.interval
					publish(#found == 0 and "error" or "choose", #found == 0 and "no_lists" or nil)
				end
			end)
		end
	end)
end

local function loadConfig()
	generation += 1
	work = nil
	noctalia.setUpdateInterval(IDLE)
	local server = shared.trim(noctalia.getConfig("server_url") or "")
	local direct = shared.trim(noctalia.getConfig("collection_url") or "")
	local username = shared.trim(noctalia.getConfig("username") or "")
	local password = noctalia.expandPath(noctalia.getConfig("password_file") or "")
	local base = dav.url(server)
	local exact = if direct ~= "" then (if server == "" then dav.url(direct) elseif base then dav.resolve(base, direct) else nil) else nil
	cfg = {
		server = base or exact,
		exact = exact and dav.collection(exact),
		username = username,
		password = password or "",
		interval = math.clamp(tonumber(noctalia.getConfig("refresh_minutes")) or 5, 1, 60) * 60,
	}
	if server == "" and direct == "" then
		cfg.error = "setup"
	elseif (server ~= "" and not base) or (direct ~= "" and not exact) then
		cfg.error = "url"
	elseif username == "" or cfg.password:sub(1, 1) ~= "/" then
		cfg.error = "credential_settings"
	end
	selected, choices, nextSync, failures = nil, {}, 0, 0
	resetSnapshot()
	sync(true)
end

local function uid()
	uidCount += 1
	-- Collisions never overwrite anything: creation uses If-None-Match: *.
	local parts = { string.format("%x-%x", noctalia.nowMs(), uidCount) }
	for _ = 1, 6 do
		table.insert(parts, string.format("%04x", math.random(0, 65535)))
	end
	return table.concat(parts, "-") .. "@noctalia"
end

local function splitWrite(client, url, tag, nextUrl, plan, done)
	local future = ical.serialize(plan.future)
	client.put(nextUrl, nil, future, function(created, createError, createCode)
		if not created then
			local uncertain = createCode == 0 or (createCode and createCode >= 500)
			done(false, uncertain and "split_partial" or createError, createCode)
			return
		end
		client.put(url, tag, ical.serialize(plan.previous), function(ok, err, code)
			if ok then
				done(true)
				return
			end
			if code == 0 or (code and code >= 500) then
				-- The previous write may have succeeded despite a lost response.
				done(false, "split_partial", code)
				return
			end
			client.getOne(selected.url, nextUrl, function(item)
				local node = item and ical.parse(item.raw)
				if not node or not item.etag or ical.fingerprint(node) ~= ical.fingerprint(plan.future) then
					done(false, "split_partial", code)
					return
				end
				client.remove(nextUrl, item.etag, function(removed)
					done(false, removed and err or "split_partial", code)
				end)
			end)
		end)
	end)
end

local function mutation(cmd)
	if status.phase ~= "ready" or not selected or not selected.writable then
		recordResult(cmd, false, "not_ready")
		return
	end
	local resource = cmd.id and records[cmd.id]
	if cmd.kind ~= "create" and (not resource or not resource.etag or cmd.etag ~= resource.etag) then
		recordResult(cmd, false, "conflict")
		return
	end
	local stamp = os.date("!%Y%m%dT%H%M%SZ")
	local rid = tonumber(cmd.rid)
	local raw, date, name
	if cmd.kind ~= "toggle" and cmd.kind ~= "delete" then
		name = type(cmd.title) == "string" and shared.trim(cmd.title) or ""
		date = type(cmd.date) == "string" and day.parse(cmd.date)
		if #name == 0 or #name > 1024 or not utf8.len(name) or name:find("[%z\1-\8\11\12\14-\31\127]")
			or not date or date < day.of(1900, 1, 1) or date > day.of(9998, 12, 30)
		then
			recordResult(cmd, false, "invalid_task")
			return
		end
		raw, date = recur.make(cmd.freq, cmd.weekdays, date)
		if not date then
			recordResult(cmd, false, "invalid_repeat")
			return
		end
	end

	local doc, plan, newUrl, removeResource
	if cmd.kind == "create" then
		local id = uid()
		doc, newUrl = tasks.new(id, name, date, raw, stamp), selected.url .. id .. ".ics"
	else
		local root = ical.parse(resource.raw)
		local task, node
		if root then
			task, node = tasks.read(root, resource.url, resource.etag)
		end
		if not task or not rid or rid % 1 ~= 0 or task.readOnly then
			recordResult(cmd, false, "invalid_task")
			return
		end
		if cmd.kind == "delete" then
			local occurrence = node.exceptions[tostring(rid)]
			if not occurrence and not tasks.isBaseOn(task, rid) then
				recordResult(cmd, false, "invalid_task")
				return
			end
			if cmd.scope == "all" then
				removeResource = true
			elseif cmd.scope == "future" then
				local action = tasks.removeFuture(task, node, rid, stamp)
				removeResource = action == "delete"
				doc = action == "update" and root or nil
			elseif cmd.scope == "one" and tasks.removeOccurrence(task, node, rid, stamp) then
				doc = root
			end
		elseif cmd.kind == "toggle" and type(cmd.done) == "boolean" and tasks.toggle(task, node, rid, cmd.done, stamp, shared.today()) then
			doc = root
		elseif cmd.kind == "edit" then
			if cmd.scope == "future" then
				local id, err = uid(), nil
				plan, err = tasks.split(task, node, rid, id, name, date, raw, stamp)
				if not plan then
					recordResult(cmd, false, err)
					return
				end
				doc, newUrl = plan.previous, selected.url .. id .. ".ics"
			elseif tasks.edit(task, node, rid, name, date, raw, stamp) then
				doc = root
			end
		end
	end
	if not doc and not removeResource then
		recordResult(cmd, false, "invalid_task")
		return
	end
	publish("saving")
	connection(function(client, err)
		if not client then
			recordResult(cmd, false, err)
			syncError(err)
			return
		end
		local function done(ok, writeError, code)
			recordResult(cmd, ok, writeError, code, date)
			getTasks(client)
		end
		if removeResource then
			client.remove(resource.url, resource.etag, done)
		elseif plan and plan.future then
			splitWrite(client, resource.url, resource.etag, newUrl, plan, done)
		else
			client.put(resource and resource.url or newUrl, resource and resource.etag, ical.serialize(doc), done)
		end
	end)
end

function onConfigChanged()
	loadConfig()
end

function update()
	if work then
		runWork()
	elseif not cfg.error and status.phase ~= "saving" and status.phase ~= "syncing" and os.time() >= nextSync then
		sync(false)
	end
end

noctalia.state.watch(shared.command, function(cmd)
	if type(cmd) ~= "table" then
		return
	end
	if cmd.kind == "refresh" then
		if status.phase ~= "saving" and status.phase ~= "syncing" then
			sync(true)
		end
	elseif cmd.kind == "choose" then
		if status.phase == "saving" or status.phase == "syncing" then
			return
		end
		for _, item in ipairs(choices) do
			if item.url == cmd.url then
				selected = item
				resetSnapshot()
				remember(item)
				sync(false)
				break
			end
		end
	elseif cmd.kind == "create" or cmd.kind == "edit" or cmd.kind == "toggle" or cmd.kind == "delete" then
		mutation(cmd)
	end
end)

loadConfig()
