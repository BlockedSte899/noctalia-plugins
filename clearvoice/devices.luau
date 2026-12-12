local tr = noctalia.tr
local opened, snapshot = false, nil
local order, devices, selected = {}, {}, {}
local render

local function label(text, color, size)
	return ui.label({ text = text, color = color or "on_surface", fontSize = size or 14 })
end

local function action(glyph, hint, callback, enabled)
	return ui.button({
		glyph = glyph, tooltip = tr(hint), onClick = callback, variant = "ghost",
		controlSize = "sm", width = 32, enabled = enabled ~= false,
	})
end

local function change(channel, index, device)
	local list = order[channel]
	if device then
		for i, other in ipairs(list) do
			if other.id == device.id then
				if i == index then return end
				list[i] = list[index]
				break
			end
		end
		list[index] = { id = device.id, label = device.label }
	elseif list[index] then
		table.remove(list, index)
	else
		return
	end
	noctalia.state.set("setPreferences", order)
	render()
end

local function section(channel, children)
	local list = order[channel]
	local online, choices, labels = {}, {}, {}
	for _, device in ipairs(devices[channel] or {}) do
		if not online[device.id] then
			online[device.id] = device
			labels[device.label] = (labels[device.label] or 0) + 1
			table.insert(choices, device)
		end
	end
	for _, item in ipairs(list) do
		if not online[item.id] then table.insert(choices, item) end
	end
	table.insert(children, label(tr(channel .. "_devices"), "primary", 16))

	local function row(index)
		local item = list[index]
		local active = item and selected[channel] == item.id
		local options = { tr(index == 1 and #list <= 1 and "automatic" or "none") }
		local values, current = {}, 0
		for _, choice in ipairs(choices) do
			local chosen = item and choice.id == item.id
			-- Existing rows can swap priorities; the extra row offers unused devices only.
			local used = false
			for _, saved in ipairs(list) do
				if saved.id == choice.id then used = true break end
			end
			if item or not used then
				local text = choice.label
				if not online[choice.id] then
					text ..= " · " .. tr("disconnected")
				elseif labels[text] > 1 then
					text ..= " · " .. choice.name
				end
				table.insert(options, text)
				table.insert(values, choice)
				if chosen then current = #values end
			end
		end
		table.insert(children, ui.row({ align = "center", gap = 8 }, {
			label(tostring(index) .. ".", "on_surface_variant"),
			ui.select({
				key = channel .. tostring(index), options = options, selectedIndex = current,
				width = 400, enabled = #values > 0,
				onChange = function(value)
					change(channel, index, values[tonumber(value)])
				end,
			}),
			label(active and "✓" or "", "primary", 16),
		}))
	end

	for i = 1, #list + 1 do row(i) end
	if not next(online) then table.insert(children, label(tr("no_devices"), "on_surface_variant")) end
end

render = function()
	if not opened then return end
	local children = {}
	if noctalia.getConfig("microphone") == "named" then section("input", children) end
	if noctalia.getConfig("speakers") == "named" then section("output", children) end
	panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
		ui.row({ align = "center", gap = 8 }, {
			label(tr("prioritize"), "primary", 17),
			ui.spacer({ flexGrow = 1 }),
			action("settings", "settings", function() noctalia.openSettings() end),
			action("x", "close", function() panel.close() end),
		}),
		ui.label({ text = tr("priority_help"), fontSize = 13, color = "on_surface_variant",
			maxWidth = 480, maxLines = 3 }),
		ui.scroll({ key = "devices", flexGrow = 1, gap = 8 }, children),
	}))
end

local function refresh(status)
	if not opened then return end
	status = status or {}
	if status.stopped or status.cleaning then panel.close() return end
	devices, selected = status.devices or {}, status.selected or {}
	local current = noctalia.json.encode({ devices = devices, selected = selected })
	if current ~= snapshot then
		snapshot = current
		render()
	end
end

function onOpen()
	opened, snapshot = true, nil
	order = noctalia.state.get("preferences") or { input = {}, output = {} }
	refresh(noctalia.state.get("status"))
end

function onClose()
	opened = false
end

noctalia.state.watch("status", refresh)
