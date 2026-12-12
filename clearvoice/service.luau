local dir, path
local cfg, startup = {}, {}
local lastError, lastSeen, lastLaunch = nil, 0, 0
local preparing, paused, prepared = false, false, false
local mode, cleaning, generation = nil, false, 0
local lastGpuError, loadingSince

local function save()
	if mode == "run" then noctalia.writeFile(path, noctalia.json.encode(cfg)) end
end

function onConfigChanged()
	local selected = noctalia.getConfig("storage")
	if cleaning then return end
	if mode ~= selected then
		mode = selected
		generation += 1
		dir = noctalia.pluginDataDir()
		path = dir .. "/audio.json"
		lastError, lastSeen, lastLaunch = nil, 0, 0
		preparing, paused, prepared = false, false, false
		startup = {}
		if mode == "remove" then
			noctalia.state.set("status", { cleaning = true })
		else
			local raw = noctalia.readFile(path)
			local previous = raw and noctalia.json.decode(raw)
			cfg.preferences = (previous and previous.preferences) or { input = {}, output = {} }
			noctalia.state.set("preferences", cfg.preferences)
		end
		cfg.routes = nil
	end
	if mode ~= "run" then return end
	local input, output = noctalia.getConfig("input"), noctalia.getConfig("output")
	if startup.input ~= input then cfg.input = input end
	if startup.output ~= output then cfg.output = output end
	startup = { input = input, output = output }
	cfg.algorithm = noctalia.getConfig("algorithm")
	cfg.quality = noctalia.getConfig("quality")
	cfg.block = noctalia.getConfig("block")
	cfg.device = noctalia.getConfig("device")
	cfg.gpu = noctalia.getConfig("gpu")
	cfg.threads = noctalia.getConfig("threads")
	cfg.source = noctalia.getConfig("source")
	cfg.sink = noctalia.getConfig("sink")
	local previous = cfg.routes
	cfg.routes = {
		input = { noctalia.getConfig("microphone"), noctalia.getConfig("microphone_backup") },
		output = { noctalia.getConfig("speakers"), noctalia.getConfig("speakers_backup") },
	}
	cfg.fallback = noctalia.getConfig("fallback")
	cfg.models = noctalia.getConfig("models")
	if cfg.models == "" then cfg.models = dir .. "/models" end
	save()
	if previous and ((cfg.routes.input[1] == "named" and previous.input[1] ~= "named")
		or (cfg.routes.output[1] == "named" and previous.output[1] ~= "named")) then
		noctalia.togglePanel("blockedste899/clearvoice:devices")
	end
end

local function toggle(channel)
	if mode ~= "run" then return end
	if channel == "both" then
		local enabled = not (cfg.input or cfg.output)
		cfg.input, cfg.output = enabled, enabled
	elseif channel == "input" or channel == "output" then
		cfg[channel] = not cfg[channel]
	else
		return
	end
	save()
end

function onIpc(event)
	toggle(event)
end

local function publish(s)
	if s.gpu_error and s.gpu_error ~= lastGpuError then
		noctalia.notify("ClearVoice", noctalia.tr("gpu_error") .. " " .. s.gpu_error)
	end
	lastGpuError = s.gpu_error
	if s.gpu_loading then
		loadingSince = loadingSince or os.time()
		if os.time() - loadingSince > 4 then
			noctalia.notify("ClearVoice", noctalia.tr("gpu_loading"))
			loadingSince = math.huge
		end
	else
		if loadingSince == math.huge and not s.gpu_error and s.engine and not s.engine:find("CPU") then
			noctalia.notify("ClearVoice", noctalia.tr("gpu_ready") .. " " .. s.engine)
		end
		loadingSince = nil
	end
	if s.error and s.error ~= lastError then
		noctalia.notify("ClearVoice", s.error)
	end
	lastError = s.error
	noctalia.state.set("status", s)
end

local function quote(s)
	return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function cleanup()
	local function complete(result)
		cleaning = false
		if noctalia.getConfig("storage") ~= "remove" then
			onConfigChanged()
			return
		end
		-- Installation or device shutdown still holds the directory lock.
		if result.exitCode == 75 then return end
		paused = true
		if result.exitCode == 0 then
			publish({ stopped = true })
			if result.stdout:find("removed") then
				noctalia.notify("ClearVoice", noctalia.tr("removed"))
			end
		else
			publish({ error = noctalia.tr("remove_failed") })
		end
	end
	cleaning = true
	if not noctalia.runAsync({ "sh", noctalia.pluginDir() .. "/cleanup.sh", dir }, complete) then
		complete({ exitCode = 1 })
	end
end

function update()
	if preparing or paused or cleaning then return end
	if mode == "remove" then
		cleanup()
		return
	end
	local now = os.time()
	if now - lastSeen < 8 or now - lastLaunch < 8 then return end
	if lastLaunch > 0 then publish({ error = noctalia.tr("offline") }) end
	lastLaunch = now
	local python = noctalia.getConfig("python")
	local current = generation
	local cmd = "exec sh " .. quote(noctalia.pluginDir() .. "/start.sh") .. " " .. quote(path) .. " " .. quote(python)
	noctalia.runStream(cmd, function(line)
		if current ~= generation then return end
		local s = noctalia.json.decode(line)
		if type(s) == "table" then
			lastSeen = os.time()
			if s.preparing then
				preparing = true
				noctalia.notify("ClearVoice", noctalia.tr("installing"))
			elseif s.failed then
				preparing, paused = false, true
				s.error = noctalia.tr("install_failed") .. " " .. dir .. "/install.log"
			elseif s.prepared then
				preparing, prepared = false, true
				return
			elseif prepared then
				prepared = false
				noctalia.notify("ClearVoice", noctalia.tr("ready"))
			end
			publish(s)
		end
	end)
end

onConfigChanged()
noctalia.state.watch("setPreferences", function(preferences)
	if mode ~= "run" then return end
	cfg.preferences = preferences
	save()
	noctalia.state.set("preferences", preferences)
end)
noctalia.state.watch("toggle", function(request) toggle(request.channel) end)
noctalia.setUpdateInterval(2000)
update()
