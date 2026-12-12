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

local function change(channel, index, destination, device)
	local list = order[channel]
	if device then
		table.insert(list, { id = device.id, label = device.label })
	else
		local item = table.remove(list, index)
		if destination then table.insert(list, destination, item) end
	end
	noctalia.state.set("setPreferences", order)
	render()
end

local function section(channel, children)
	local list = order[channel]
	local online, ranked = {}, {}
	for _, device in ipairs(devices[channel] or {}) do online[device.id] = device end
	table.insert(children, label(tr(channel .. "_devices"), "primary", 16))

	local function row(item, index)
		local live = online[item.id]
		local active = selected[channel] == item.id
		local details = {
			ui.label({ text = live and live.label or item.label, maxLines = 1,
				color = active and "primary" or "on_surface", fontSize = 14 }),
			ui.label({ text = live and live.name or tr("disconnected"), maxLines = 1,
				color = "on_surface_variant", fontSize = 11 }),
		}
		local parts = {
			label(index and tostring(index) .. "." or "–", "on_surface_variant"),
			ui.column({ flexGrow = 1, width = 0, gap = 3 }, details),
		}
		if active then table.insert(parts, label("✓", "primary", 16)) end
		if index then
			table.insert(parts, action("arrow-up", "higher", function()
				change(channel, index, index - 1)
			end, index > 1))
			table.insert(parts, action("arrow-down", "lower", function()
				change(channel, index, index + 1)
			end, index < #list))
			table.insert(parts, action("x", "unrank", function() change(channel, index) end))
		else
			table.insert(parts, action("plus", "rank", function()
				change(channel, nil, nil, item)
			end))
		end
		table.insert(children, ui.row({
			align = "center", gap = 6, padding = 9, radius = 12, fill = "surface_container",
		}, parts))
	end

	for i, item in ipairs(list) do
		ranked[item.id] = true
		row(item, i)
	end
	for _, item in ipairs(devices[channel] or {}) do
		if not ranked[item.id] then row(item) end
	end
	if not next(online) then table.insert(children, label(tr("no_devices"), "on_surface_variant")) end
end

render = function()
	if not opened then return end
	local children = {}
	section("input", children)
	section("output", children)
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
