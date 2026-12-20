--!nonstrict
local day = require("./lib/day.luau")
local hover = require("./lib/hover.luau")
local monthWheel = require("./lib/month-wheel.luau")
local shared = require("./lib/shared.luau")
local stats = require("./lib/stats.luau")
local tasks = require("./lib/tasks.luau")

local tr = noctalia.tr
local FREQUENCIES = { "ONCE", "DAILY", "WEEKLY", "MONTHLY", "YEARLY" }
local SURFACE, MUTED, ACCENT = "surface_container", "on_surface_variant", "primary"
local HEAT = { "surface_container_highest", "primary/0.22", "primary/0.42", "primary/0.68", "primary" }
local snapshot = noctalia.state.get(shared.snapshot) or { tasks = {} }
local status = noctalia.state.get(shared.status) or {}
local today = shared.today()
local selected = today
local statsYear, statsMonth = day.parts(today)
local tab, opened = "agenda", false
local choosing = false
local editor, deleting, flash, pending, monthCache, yearCache
local editorId, serial, ticks, openRevision = 0, 0, 0, 0
local events = {}
local weekStart = 1 -- Monday; replaced with LC_TIME's first weekday below.
local hovered = hover.new(2000)
local wheel = monthWheel.new()
local render

local function label(text, size, color, options)
	local props = options or {}
	props.text, props.fontSize, props.color = text, size, color or "on_surface"
	return ui.label(props)
end

local function headline(text, size)
	return label(text, size or 16, nil, { fontWeight = "semibold" })
end

local function icon(glyph, hint, callback, enabled)
	return ui.button({
		glyph = glyph, tooltip = hint, variant = "ghost", controlSize = "sm",
		enabled = enabled ~= false, onClick = callback, width = 32,
	})
end

local function button(text, callback, options)
	local props = options or {}
	props.text, props.onClick = text, callback
	props.controlSize = props.controlSize or "sm"
	return ui.button(props)
end

local function row(children, props)
	return ui.row(props or { align = "center", gap = 8 }, children)
end

local function card(children, options)
	return ui.column(options or { fill = SURFACE, radius = 14, padding = 12, gap = 8 }, children)
end

local function spacer()
	return ui.spacer({ flexGrow = 1 })
end

local function localDay(ts)
	return day.parse(noctalia.formatTime("%Y-%m-%d", ts))
end

local function refreshEvents()
	events = {}
	if noctalia.getConfig("show_events") ~= false then
		for _, event in ipairs(noctalia.calendarEvents() or {}) do
			local start = localDay(math.floor(event.startMs / 1000))
			local stop = localDay(math.floor(math.max(event.startMs, event.endMs - 1) / 1000))
			if start and stop then
				table.insert(events, { item = event, first = start, last = stop })
			end
		end
	end
end

local function busy()
	return pending ~= nil or status.phase == "loading" or status.phase == "saving" or status.phase == "syncing"
end

local function canWrite()
	return status.phase == "ready" and status.writable == true and pending == nil
end

local function command(cmd)
	noctalia.state.set(shared.command, cmd)
end

local function send(cmd)
	serial += 1
	cmd.token = tostring(noctalia.nowMs()) .. ":" .. tostring(serial)
	cmd.openRevision = openRevision
	pending, flash = cmd, nil
	command(cmd)
	render()
end

local function errorText(key, code)
	local text = tr("error." .. key)
	return code and code >= 400 and (text .. " (HTTP " .. tostring(code) .. ")") or text
end

local redrawPending = false

local function activeCache()
	if tab == "stats" then return yearCache end
	return monthCache
end

local function updateFrames()
	local cache = activeCache()
	panel.setNeedsFrameTick(opened and (redrawPending or hover.pending(hovered)
		or (cache ~= nil and cache.work ~= nil)))
end

-- Replacing a cache drops any unfinished work for the previous snapshot.
local function schedule(cache, compute)
	cache.work = coroutine.create(function()
		cache.data = compute(function()
			if os.clock() >= cache.deadline then coroutine.yield() end
		end)
	end)
end

local function requestRender()
	if opened then
		redrawPending = true
		updateFrames()
	end
end

local function clearHover()
	hover.clear(hovered)
	updateFrames()
end

function onDelayedHover(value, key)
	local wasReady = hovered.ready
	local logical = key:gsub(":tooltip$", "")
	if value == "true" then
		hover.enter(hovered, logical, noctalia.nowMs())
		if key ~= logical then
			hover.attach(hovered, logical)
		end
	else
		-- Once the delay expires we replace just this hover target so the host
		-- notices the newly attached tooltip even with a stationary pointer.
		-- Ignore the old target's synthetic leave during that replacement.
		if key == logical and hovered.ignoreCold == logical then
			hovered.ignoreCold = nil
			return
		end
		hover.leave(hovered, logical)
	end
	updateFrames()
	-- Only the agenda highlights immediately. The charts change on tooltip expiry.
	if tab == "agenda" or wasReady ~= hovered.ready then render() end
end

local function tooltipReady(key)
	return hovered.ready and hovered.key == key
end

local function hoverKey(key)
	return tooltipReady(key) and (key .. ":tooltip") or key
end

local function jump(date)
	if not date then
		return
	end
	clearHover()
	monthWheel.reset(wheel)
	selected, editor, deleting, flash = date, nil, nil, nil
	render()
end

local function changeMonth(delta)
	if pending or editor or deleting then
		return
	end
	local candidate = day.month(selected, delta)
	if candidate >= day.of(1900, 1, 1) and candidate <= day.of(9998, 12, 31) then
		jump(candidate)
	end
end

function onCalendarScroll(offset, maximum)
	local delta = monthWheel.input(wheel, offset, maximum)
	if not delta then
		return
	end
	if pending or editor or deleting then
		render() -- recenter without changing the selection or discarding a draft
	else
		changeMonth(delta)
		render() -- also recenter at the first/last supported month
	end
end

local function openStats()
	clearHover()
	local y, m = day.parts(selected)
	local thisYear = day.parts(today)
	tab, statsYear, statsMonth = "stats", math.min(y, thisYear), m
end

local function monthName(y, m)
	return tr("month." .. tostring(m)) .. " " .. tostring(y)
end

local function monthRows(year, month)
	if not monthCache or monthCache.year ~= year or monthCache.month ~= month then
		local first = day.of(year, month, 1)
		-- Covers either a Sunday-first or a Monday-first calendar.
		local grid = first - 6
		monthCache = { year = year, month = month }
		local all = snapshot.tasks or {}
		schedule(monthCache, function(checkpoint)
			return tasks.range(all, grid, grid + 47, checkpoint)
		end)
	end
	return monthCache.data or {}
end

local function dateText(date, pattern)
	-- These are calendar dates, not instants in the user's zone.
	return noctalia.formatTime(pattern, date * 86400 + 43200, "UTC")
end

local function selectedTitle()
	return dateText(selected, noctalia.dateFormat())
end

local function header()
	local children = {
		ui.glyph({ name = "calendar-check", size = 22, color = ACCENT }),
		ui.column({ flexGrow = 1, gap = 1 }, {
			headline(tr("app.title"), 19),
			label(status.name or tr("app.subtitle"), 12, MUTED, { maxLines = 1 }),
		}),
		icon("refresh", tr("action.refresh"), function()
			flash = nil
			command({ kind = "refresh" })
			render()
		end, not busy()),
		icon("settings", tr("action.settings"), function() noctalia.openSettings() end),
	}
	if #(status.choices or {}) > 1 and status.phase ~= "choose" then
		table.insert(children, 3, icon("list", tr("action.lists"), function()
			choosing = not choosing
			render()
		end, not busy() and not editor and not deleting))
	end
	return ui.column({ gap = 10 }, {
		row(children),
		row({
			button(tr("tab.agenda"), function()
				clearHover()
				tab = "agenda"
				render()
			end, { glyph = "calendar", variant = tab == "agenda" and "primary" or "ghost", flexGrow = 1 }),
			button(tr("tab.stats"), function()
				if tab ~= "stats" then
					openStats()
				end
				render()
			end, { glyph = "chart-bar", variant = tab == "stats" and "primary" or "ghost", flexGrow = 1 }),
		}, { fill = SURFACE, radius = 8, gap = 2, align = "center" }),
	})
end

local function infoCards(children)
	local phase = status.phase or "loading"
	if flash then
		table.insert(children, card({
			label(errorText(flash.error, flash.code), 13, "error", { maxLines = 3 }),
		}))
	end
	if phase == "setup" or phase == "error" then
		local items = { label(errorText(status.error or "setup", status.code), 13, phase == "error" and "error" or MUTED, { maxLines = 4 }) }
		if snapshot.url and phase == "error" then
			table.insert(items, label(tr("state.stale"), 12, MUTED, { maxLines = 2 }))
		else
			table.insert(items, button(tr("action.settings"), function() noctalia.openSettings() end, { variant = "secondary" }))
		end
		table.insert(children, card(items))
	elseif phase ~= "ready" and phase ~= "choose" then
		table.insert(children, label(tr("state." .. phase), 12, MUTED, { maxLines = 2 }))
	elseif not status.writable then
		table.insert(children, label(tr("state.read_only"), 12, MUTED, { maxLines = 2 }))
	end
	if (snapshot.skipped or 0) > 0 then
		table.insert(children, label(tr("state.skipped", { count = snapshot.skipped }), 12, MUTED, { maxLines = 2 }))
	end
	if #(status.choices or {}) > 1 and (choosing or phase == "choose") then
		local choices = { headline(tr("state.choose")) }
		for _, entry in ipairs(status.choices) do
			table.insert(choices, button(entry.name, function()
				editor, deleting, flash, choosing = nil, nil, nil, false
				command({ kind = "choose", url = entry.url })
			end, { key = entry.url, selected = snapshot.url == entry.url, variant = "ghost", enabled = not busy(), contentAlign = "start" }))
		end
		table.insert(children, card(choices))
	end
end

local function calendarBodyHeight()
	local fontScale = tonumber(noctalia.getSetting("accessibility.font_scale")) or 1
	return 370 + math.max(0, fontScale - 1) * 60
end

local function calendar(showEvents, range)
	local y, m = day.parts(selected)
	local first = day.of(y, m, 1)
	local firstCell = first - (day.weekday(first) - weekStart) % 7
	local last = day.of(y, m, day.daysInMonth(y, m))
	local navigable = not pending and not editor and not deleting
	local parts = {
		ui.column({
			tooltip = tr("action.today"), onClick = navigable and function() jump(today) end or nil,
		}, { label(dateText(today, noctalia.dateFormat()), 14, "secondary", { maxLines = 1 }) }),
		row({
			icon("chevron-left", tr("action.prev_month"), function() changeMonth(-1) end, navigable and first > day.of(1900, 1, 1)),
			ui.column({
				flexGrow = 1, width = 0, align = "center", justify = "center",
				tooltip = tr("action.today"), onClick = navigable and function() jump(today) end or nil,
			}, { label(dateText(first, "%B %Y"), 18, nil, { fontWeight = "bold", maxLines = 1, textAlign = "center" }) }),
			icon("chevron-right", tr("action.next_month"), function() changeMonth(1) end, navigable and last < day.of(9998, 12, 31)),
		}),
	}
	local names = {}
	for i = 0, 6 do
		local weekday = (weekStart + i - 1) % 7 + 1
		names[i + 1] = label(dateText(firstCell + i, "%a"), 11, weekday >= 6 and "secondary" or MUTED,
			{ textAlign = "center", flexGrow = 1, width = 0, maxLines = 1 })
	end
	table.insert(parts, row(names, { gap = 4, height = 18 }))
	for week = 0, 5 do
		local cells = {}
		for weekday = 0, 6 do
			local date = firstCell + week * 7 + weekday
			local _, _, number = day.parts(date)
			local count, completed = 0, 0
			for _, task in ipairs(range[date] or {}) do
				count += 1
				if task.done then
					completed += 1
				end
			end
			local dots, eventTotal = {}, 0
			for _, event in ipairs(events) do
				if date >= event.first and date <= event.last then
					eventTotal += 1
					if #dots < 2 and date >= first and date <= last then
						table.insert(dots, ui.box({ width = 4, height = 4, radius = 2,
							fill = event.item.colorHex ~= "" and event.item.colorHex or "secondary" }))
					end
				end
			end
			local active = date == selected
			local outside = date < first or date > last
			local iso = day.iso(date)
			local key = "day:" .. iso
			local isHovered = navigable and hovered.key == key
			local fg = if active then "on_primary" elseif date == today then ACCENT elseif outside then MUTED else "on_surface"
			if count > 0 and not outside then
				table.insert(dots, ui.box({ width = 4, height = 4, radius = 2, fill = completed == count and "tertiary" or ACCENT }))
			end
			table.insert(cells, ui.column({
				key = hoverKey(key), align = "center", justify = "center", gap = 2, flexGrow = 1, width = 0, height = 38,
				tooltip = tooltipReady(key)
					and tr("day.tooltip", { date = iso, done = completed, total = count, events = eventTotal }) or nil,
				onHover = "onDelayedHover",
				onClick = navigable and function() jump(date) end or nil,
			}, {
				ui.column({
					width = 30, height = 30, align = "center", justify = "center", radius = 6,
					fill = active and ACCENT or isHovered and "surface_container_highest" or nil,
					border = isHovered and "outline_variant" or nil, borderWidth = isHovered and 1 or 0,
					opacity = outside and 0.65 or 1,
				}, { label(tostring(number), 14, fg, { textAlign = "center", fontWeight = outside and "normal" or "bold" }) }),
				row(dots, { width = 30, height = 4, justify = "center", align = "center", gap = 2 }),
			}))
		end
		table.insert(parts, row(cells, { gap = 4 }))
	end
	local centerKey = "month-center:" .. tostring(wheel.revision)
	local viewportHeight = calendarBodyHeight()
	local bodyHeight = viewportHeight - monthWheel.viewportPadding * 2
	local uiScale = tonumber(noctalia.getSetting("accessibility.ui_scale")) or 1
	local wheelPadding = monthWheel.padding / math.max(0.1, uiScale)
	local viewport = ui.scroll({
		key = "month-wheel", height = viewportHeight, flexGrow = 1, onScroll = "onCalendarScroll", revealKey = centerKey,
	}, {
		ui.box({ height = wheelPadding }),
		ui.column({ key = centerKey, height = bodyHeight, gap = 6 }, parts),
		ui.box({ height = wheelPadding }),
	})
	-- This viewport is an input adapter, not a scrollable month grid. Cover
	-- its native scrollbar lane; a negative gap overlaps only that chrome.
	local wheelArea = row({
		viewport, ui.box({ width = 16, height = viewportHeight, fill = SURFACE }),
	}, { gap = -16, height = viewportHeight })
	return card({ wheelArea }, {
		key = "calendar", fill = SURFACE, radius = 12, border = "outline_variant", borderWidth = 1,
		padding = 10, width = 0, flexGrow = showEvents and 3 or 1,
	})
end

local function startEditor(source)
	clearHover()
	editorId += 1
	local date = source and source.date or selected
	local weekdays = table.create(7, false)
	weekdays[day.weekday(date)] = true
	editor = {
		source = source, title = source and source.title or "", date = day.iso(date), freq = "ONCE",
		weekdays = weekdays, scope = "one", id = editorId,
	}
	flash, deleting = nil, nil
	render()
end

local function startDelete(source)
	if not canWrite() or source.readOnly then
		return
	end
	clearHover()
	deleting = { source = source, scope = source.recurring and "one" or "all" }
	editor, flash = nil, nil
	render()
end

local function deleteForm()
	local current = deleting
	local source = current.source
	local parts = {
		row({
			headline(tr("delete.title")), spacer(),
			icon("x", tr("action.cancel"), function() deleting, flash = nil, nil; render() end, not busy()),
		}),
		label(source.title ~= "" and source.title or tr("agenda.untitled"), 14, nil, { fontWeight = "medium", maxLines = 2 }),
	}
	if source.recurring then
		table.insert(parts, row({
			button(tr("delete.one"), function() current.scope = "one"; render() end,
				{ selected = current.scope == "one", enabled = not busy(), flexGrow = 1 }),
			button(tr("delete.future"), function() current.scope = "future"; render() end,
				{ selected = current.scope == "future", enabled = not busy(), flexGrow = 1 }),
			button(tr("delete.all"), function() current.scope = "all"; render() end,
				{ selected = current.scope == "all", enabled = not busy(), flexGrow = 1 }),
		}))
	end
	local hint = if not source.recurring then "delete.all_hint" elseif current.scope == "one" then "delete.one_hint"
		elseif current.scope == "future" then "delete.future_hint" else "delete.all_hint"
	table.insert(parts, label(tr(hint),
		12, MUTED, { maxLines = 3 }))
	table.insert(parts, row({
		spacer(),
		button(tr("action.cancel"), function() deleting, flash = nil, nil; render() end, { enabled = not busy() }),
		button(tr("action.delete"), function()
			if canWrite() then
				send({ kind = "delete", id = source.id, etag = source.etag, rid = source.rid, scope = current.scope })
			end
		end, { glyph = "trash", variant = "destructive", enabled = canWrite() }),
	}))
	return card(parts, {
		key = "delete-confirm", fill = "surface_container_high", radius = 10, padding = 10, gap = 8,
		border = "error/0.5", borderWidth = 1,
	})
end

local function setScope(scope)
	editor.scope = scope
	if scope == "future" and editor.source.rule then
		editor.freq = editor.source.rule.freq
		editor.weekdays = table.clone(editor.source.rule.weekdays)
	else
		editor.freq = "ONCE"
		editor.weekdays = table.create(7, false)
		editor.weekdays[day.weekday(editor.source.date)] = true
	end
	render()
end

local function save()
	if not canWrite() or not editor then
		return
	end
	local source = editor.source
	send({
		kind = source and "edit" or "create", id = source and source.id, etag = source and source.etag,
		rid = source and source.rid, title = editor.title, date = editor.date, freq = editor.freq,
		weekdays = editor.weekdays, scope = editor.scope,
	})
end

local function editForm()
	local current = editor
	local source = current.source
	local active = canWrite()
	local parts = {
		row({ headline(tr(source and "edit.title" or "edit.new")), spacer(),
			icon("x", tr("action.cancel"), function() editor, flash = nil, nil; render() end, not busy()),
		}),
		ui.input({
			key = "title:" .. current.id, value = current.title, placeholder = tr("edit.placeholder"),
			focus = true, enabled = active,
			onChange = function(value) current.title = value end,
			onSubmit = function(value) current.title = value or current.title; save() end,
		}),
	}
	if source and source.recurring and source.canSplit then
		table.insert(parts, row({
			button(tr("edit.one"), function() setScope("one") end, { selected = current.scope == "one", enabled = active, flexGrow = 1 }),
			button(tr("edit.future"), function() setScope("future") end, { selected = current.scope == "future", enabled = active, flexGrow = 1 }),
		}))
	end
	if not source or not source.recurring or current.scope == "future" then
		local buttons = {}
		for _, freq in ipairs(FREQUENCIES) do
			table.insert(buttons, button(tr("repeat." .. freq), function()
				current.freq = freq
				if freq == "WEEKLY" and not table.find(current.weekdays, true) then
					current.weekdays[day.weekday(day.parse(current.date) or selected)] = true
				end
				render()
			end, { selected = current.freq == freq, enabled = active, flexGrow = 1, variant = "ghost", fontSize = 12 }))
		end
		table.insert(parts, label(tr("edit.repeat"), 12, MUTED))
		table.insert(parts, row(buttons, { gap = 3, align = "center" }))
		if current.freq == "WEEKLY" then
			local weekdays = {}
			for i = 1, 7 do
				table.insert(weekdays, button(tr("weekday." .. i), function()
					current.weekdays[i] = not current.weekdays[i]
					render()
				end, { selected = current.weekdays[i], enabled = active, flexGrow = 1 }))
			end
			table.insert(parts, row(weekdays))
			table.insert(parts, label(tr("edit.weekdays_hint"), 11, MUTED, { maxLines = 2 }))
		end
	end
	table.insert(parts, row({
		label(tr("edit.date"), 12, MUTED),
		ui.input({
			key = "date:" .. current.id, value = current.date, placeholder = "YYYY-MM-DD", flexGrow = 1,
			enabled = active, onChange = function(value) current.date = value end,
		}),
		button(tr("action.save"), save, { variant = "primary", glyph = "check", enabled = active }),
	}, { key = "date-save", gap = 8, align = "center" }))
	return card(parts, { key = "editor:" .. tostring(current.id), fill = SURFACE, radius = 14, padding = 12, gap = 8 })
end

local function eventsCard()
	local list = {}
	local timeFormat = noctalia.getSetting("calendar.event_time_format") or noctalia.timeFormat()
	for _, event in ipairs(events) do
		if selected >= event.first and selected <= event.last then
			local item = event.item
			local time = item.allDay and tr("agenda.all_day") or noctalia.formatTime(timeFormat, math.floor(item.startMs / 1000))
			local details = {
				label(item.title ~= "" and item.title or tr("agenda.events"), 14, nil, { maxLines = 2, fontWeight = "medium" }),
				label(time, 12, MUTED, { maxLines = 1 }),
			}
			if item.location and item.location ~= "" then
				table.insert(details, label(item.location, 12, MUTED, { maxLines = 2 }))
			end
			if item.calendarName and item.calendarName ~= "" then
				table.insert(details, label(item.calendarName, 11, MUTED, { maxLines = 1 }))
			end
			table.insert(list, row({
				ui.box({ width = 4, height = 16, radius = 2, fill = item.colorHex ~= "" and item.colorHex or "secondary" }),
				ui.column({ width = 0, flexGrow = 1, gap = 3 }, details),
			}, { key = item.id .. ":" .. tostring(item.startMs), align = "start", gap = 8, paddingV = 4 }))
		end
	end
	if #list == 0 then
		table.insert(list, label(tr("agenda.no_events"), 13, MUTED, { maxLines = 3 }))
	end
	return card({
		label(dateText(selected, noctalia.getSetting("calendar.event_date_format") or noctalia.dateFormat()),
			14, nil, { fontWeight = "bold", maxLines = 1 }),
		ui.scroll({ flexGrow = 1, gap = 8, key = "events:" .. tostring(selected) }, list),
		label(tr("agenda.events_read_only"), 11, MUTED, { maxLines = 2 }),
	}, {
		key = "events", width = 0, flexGrow = 2, fill = SURFACE, radius = 12,
		border = "outline_variant", borderWidth = 1, padding = 12, gap = 12,
	})
end

local function agenda(children)
	local y, m = day.parts(selected)
	local range = monthRows(y, m)
	local visible = range[selected] or {}
	local showEvents = noctalia.getConfig("show_events") ~= false
	local top = { calendar(showEvents, range) }
	if showEvents then
		table.insert(top, eventsCard())
	end
	table.insert(children, row(top, { key = "calendar-events", height = calendarBodyHeight() + 20, align = "stretch", gap = 12 }))
	if not monthCache.data then
		table.insert(children, label(tr("state.loading"), 13, MUTED))
		return
	end
	local taskParts = {}
	local complete = 0
	for _, task in ipairs(visible) do
		if task.done then
			complete += 1
		end
	end
	table.insert(taskParts, row({
		ui.column({ flexGrow = 1, gap = 2 }, {
			headline(tr("agenda.tasks")),
			label(selectedTitle(), 12, MUTED, { maxLines = 1 }),
			label(tr("agenda.progress", { done = complete, total = #visible }), 12, MUTED),
		}),
		button(tr("action.add"), function() startEditor(nil) end, { glyph = "plus", variant = "primary", enabled = canWrite() and not editor and not deleting }),
	}))
	if deleting then
		table.insert(taskParts, deleteForm())
	elseif editor then
		table.insert(taskParts, editForm())
	end
	if #visible == 0 then
		table.insert(taskParts, label(tr(snapshot.url and "agenda.empty" or "agenda.connect"), 13, MUTED, { maxLines = 3 }))
	else
		for _, task in ipairs(visible) do
			local name = task.title ~= "" and task.title or tr("agenda.untitled")
			local enabled = canWrite() and not editor and not deleting and not task.readOnly
			local caption = task.readOnly and tr("agenda.unsupported") or (task.recurring and tr("agenda.habit") or nil)
			local text = { label(name, 14, task.done and MUTED or "on_surface", { maxLines = 2, fontWeight = "medium" }) }
			if caption then
				table.insert(text, label(caption, 11, MUTED, { maxLines = 1 }))
			end
			table.insert(taskParts, row({
				ui.button({
					glyph = task.done and "checkbox" or "square", tooltip = tr(task.done and "action.uncheck" or "action.check"),
					variant = task.done and "primary" or "ghost", controlSize = "sm", width = 34, enabled = enabled,
					onClick = function()
						send({ kind = "toggle", rid = task.rid, id = task.id, etag = task.etag, done = not task.done })
					end,
				}),
				ui.column({ flexGrow = 1, gap = 2 }, text),
				icon("pencil", tr("action.edit"), function() startEditor(task) end, enabled),
				icon("trash", tr("action.delete"), function() startDelete(task) end, enabled),
			}, { key = task.id .. ":" .. tostring(task.rid), fill = "surface_container_high", radius = 10, padding = 7, gap = 8, align = "center" }))
		end
	end
	table.insert(children, card(taskParts, {
		key = "tasks-card", fill = SURFACE, radius = 12, padding = 12, gap = 10,
		border = "outline_variant", borderWidth = 1,
	}))
end

local heatMode

local function heatTooltip(date, done, total, percent)
	local iso = day.iso(date)
	if date > today then return tr("stats.future", { date = iso }) end
	if total == 0 then return tr("stats.empty_cell", { date = iso }) end
	if not percent then return tr("stats.cell", { date = iso, count = done }) end
	return tr("stats.percent_cell", {
		date = iso, done = done, total = total, percent = math.floor(done * 100 / total),
	})
end

local function modeButton(mode)
	return button(tr("stats.mode_" .. mode), function()
		if heatMode == mode then return end
		clearHover()
		heatMode = mode
		if yearCache then yearCache.heatmap = nil end
		requestRender()
	end, { variant = heatMode == mode and "primary" or "ghost" })
end

local function heatmap(data)
	local percent = heatMode == "percent"
	local active = hovered.ready and hovered.key and hovered.key:match("^heat:") ~= nil
	if not active and yearCache.heatmap then return yearCache.heatmap end
	local start = data.first - day.weekday(data.first) + 1
	local weeks = (data.last - start) // 7 + 1
	local columns, months = {}, {}
	for week = 0, weeks - 1 do
		local _, month = day.parts(math.max(data.first, start + week * 7))
		months[month] = (months[month] or 0) + 1
		local cells = {}
		for weekday = 0, 6 do
			local date = start + week * 7 + weekday
			local daily = data.days[date]
			local done, total = daily and daily.done or 0, daily and daily.total or 0
			local inYear = date >= data.first and date <= data.last
			local key = "heat:" .. tostring(date)
			table.insert(cells, ui.box({
				key = hoverKey(key), height = 8, radius = 2,
				fill = if not inYear then "surface_container" elseif date > today then "surface_container_low"
					else HEAT[stats.heatLevel(done, total, percent)],
				border = date == today and ACCENT or nil, borderWidth = date == today and 1 or 0,
				tooltip = inYear and active and hovered.key == key
					and heatTooltip(date, done, total, percent) or nil,
				onHover = inYear and "onDelayedHover" or nil,
				onClick = inYear and function()
					if editor or deleting or pending then return end
					tab = "agenda"
					jump(date)
				end or nil,
			}))
		end
		table.insert(columns, ui.column({ flexGrow = 1, width = 0, gap = 2 }, cells))
	end
	local axis = {}
	for month = 1, 12 do
		local name = tr("month." .. month)
		local short = name:sub(1, (utf8.offset(name, 4) or #name + 1) - 1)
		table.insert(axis, ui.column({ flexGrow = months[month] or 1, width = 0 }, {
			label(short, 10, MUTED, { maxLines = 1 }),
		}))
	end
	local legend = { modeButton("count"), modeButton("percent"), spacer(), label(percent and "0%" or tr("stats.less"), 11, MUTED) }
	for _, color in ipairs(HEAT) do
		table.insert(legend, ui.box({ width = 9, height = 9, radius = 2, fill = color }))
	end
	table.insert(legend, label(percent and "100%" or tr("stats.more"), 11, MUTED))
	local grid = card({
		row({ headline(tr("stats.heatmap")), spacer(), label(tr("stats.total", { count = data.total }), 12, ACCENT) }),
		row(axis, { gap = 2 }),
		row(columns, { gap = 2 }),
		row(legend, { gap = 4, align = "center" }),
		label(tr(percent and "stats.percent_hint" or "stats.heatmap_hint"), 11, MUTED, { maxLines = 2 }),
	})
	if not active then yearCache.heatmap = grid end
	return grid
end

local function weeklyBars(data)
	local endAt = math.min(data.last, today)
	local endWeek = endAt - day.weekday(endAt) + 1
	local counts, peak = {}, 1
	for week = -11, 0 do
		local first = endWeek + week * 7
		local count = 0
		for date = first, first + 6 do
			count += data.counts[date] or 0
		end
		table.insert(counts, { date = first, count = count })
		peak = math.max(peak, count)
	end
	local bars = {}
	for i, item in ipairs(counts) do
		local key = "week:" .. tostring(item.date)
		table.insert(bars, ui.column({
			key = hoverKey(key), flexGrow = 1, width = 0, height = 65, justify = "end", gap = 2,
			tooltip = tooltipReady(key) and tr("stats.cell", { date = day.iso(item.date), count = item.count }) or nil,
			onHover = "onDelayedHover",
		}, {
			ui.box({ height = math.max(2, math.floor(item.count / peak * 45)), radius = 3, fill = item.count == 0 and HEAT[1] or ACCENT }),
			label(i % 3 == 1 and day.iso(item.date):sub(6) or " ", 10, MUTED, { textAlign = "center", maxLines = 1 }),
		}))
	end
	return card({
		headline(tr("stats.weeks")),
		row(bars, { gap = 4, align = "end" }),
		label(tr("stats.weeks_hint"), 11, MUTED, { maxLines = 2 }),
	})
end

local function statistics(children)
	local currentYear = day.parts(today)
	table.insert(children, row({
		headline(tr("stats.title"), 18), spacer(),
		icon("chevron-left", tr("stats.prev"), function() statsYear -= 1; render() end, statsYear > 1900),
		label(tostring(statsYear), 15),
		icon("chevron-right", tr("stats.next"), function() statsYear += 1; render() end, statsYear < currentYear),
	}))
	if not snapshot.url then
		table.insert(children, card({ label(tr("agenda.connect"), 13, MUTED, { maxLines = 3 }) }))
		return
	end
	if not yearCache or yearCache.year ~= statsYear or yearCache.today ~= today then
		local all, year, through = snapshot.tasks, statsYear, today
		yearCache = { year = year, today = through }
		schedule(yearCache, function(checkpoint)
			return stats.year(all, year, through, localDay, checkpoint)
		end)
	end
	local data = yearCache.data
	if not data then
		table.insert(children, label(tr("state.loading"), 13, MUTED))
		return
	end
	local month = data.months[statsMonth]
	local done, total = month and month.done or 0, month and month.total or 0
	local ratio = total > 0 and done / total or 0
	table.insert(children, card({
		row({
			ui.ring({ width = 58, height = 58, progress = ratio, thickness = 7, fill = ACCENT, track = HEAT[1] }),
			ui.column({ flexGrow = 1, gap = 3 }, {
				headline(monthName(statsYear, statsMonth)),
				label(total == 0 and tr("stats.no_due") or tr("stats.ratio", { percent = math.floor(ratio * 100 + 0.5), done = done, total = total }),
					13, MUTED, { maxLines = 2 }),
			}),
			icon("chevron-left", tr("action.prev_month"), function() statsMonth -= 1; render() end, statsMonth > 1),
			icon("chevron-right", tr("action.next_month"), function() statsMonth += 1; render() end, statsMonth < 12),
		}),
	}))
	table.insert(children, heatmap(data))
	table.insert(children, weeklyBars(data))
	local streaks = { headline(tr("stats.streaks")), label(tr("stats.streak_hint"), 11, MUTED, { maxLines = 2 }) }
	if #data.habits == 0 then
		table.insert(streaks, label(tr("stats.no_habits"), 13, MUTED, { maxLines = 2 }))
	else
		for _, habit in ipairs(data.habits) do
			table.insert(streaks, row({
				ui.glyph({ name = "flame", size = 15, color = habit.current > 0 and ACCENT or MUTED }),
				label(habit.title ~= "" and habit.title or tr("agenda.untitled"), 13, nil, { flexGrow = 1, maxLines = 2 }),
				label(tr("stats.streak", { current = habit.current, best = habit.best }), 12, MUTED),
			}))
		end
	end
	table.insert(children, card(streaks, { key = "stats-streaks", fill = SURFACE, radius = 14, padding = 12, gap = 8 }))
end

function render()
	redrawPending = false
	if not opened then
		return
	end
	local children = {}
	infoCards(children)
	if tab == "agenda" then
		agenda(children)
	else
		statistics(children)
	end
	local reveal = tab == "agenda" and (deleting and "delete-confirm" or editor and ("editor:" .. tostring(editor.id))) or nil
	-- Without flexGrow on the root, it measures itself at the full content
	-- height. Its scroll child then also grows, escaping the host panel instead
	-- of getting a bounded viewport (especially with larger fonts).
	panel.render(ui.column({ flexGrow = 1, gap = 10, clip = true }, {
		header(),
		ui.scroll({ flexGrow = 1, gap = 8, key = tab, revealKey = reveal }, children),
	}))
	updateFrames()
end

local function resetHeatMode()
	heatMode = noctalia.getConfig("heatmap_mode") == "percent" and "percent" or "count"
	if yearCache then yearCache.heatmap = nil end
end

function onOpen(context)
	opened, today = true, shared.today()
	resetHeatMode()
	openRevision += 1
	clearHover()
	monthWheel.reset(wheel)
	selected, editor, deleting, flash, choosing = today, nil, nil, nil, false
	if context == "stats" then
		openStats()
	else
		tab = "agenda"
	end
	refreshEvents()
	panel.setWantsSecondTicks(true)
	render()
end

function onClose()
	opened = false
	clearHover()
end

function onFrameTick()
	if not opened then return end
	local changed = hover.advance(hovered, noctalia.nowMs())
	local cache = activeCache()
	if cache and cache.work then
		cache.deadline = os.clock() + 0.003
		local ok, err = coroutine.resume(cache.work)
		if coroutine.status(cache.work) == "dead" then
			cache.work = nil
			if not ok then error(err) end
			redrawPending = true
		end
	elseif changed or redrawPending then
		render()
	end
	updateFrames()
end

function onConfigChanged()
	resetHeatMode()
	refreshEvents()
	render()
end

function update()
	local now = shared.today()
	ticks += 1
	if today ~= now or ticks % 30 == 0 then
		today = now
		refreshEvents()
		render()
	end
end

noctalia.state.watch(shared.status, function(value)
	status = value or {}
	if status.phase == "setup" then
		pending, editor, deleting = nil, nil, nil
	end
	requestRender()
end)
noctalia.state.watch(shared.snapshot, function(value)
	snapshot = value or { tasks = {} }
	if not snapshot.url then
		pending, editor, deleting = nil, nil, nil
	end
	monthCache, yearCache = nil, nil
	requestRender()
end)
noctalia.state.watch(shared.result, function(value)
	if value and pending and value.token == pending.token then
		if value.ok then
			if pending.kind == "delete" then
				deleting, editor = nil, nil
			elseif pending.kind ~= "toggle" and pending.openRevision == openRevision then
				local date = value.date or day.parse(pending.date)
				if date then
					selected = date
				end
				editor = nil
			end
		else
			flash = { error = value.error or "internal", code = value.code }
		end
		pending = nil
		requestRender()
	end
end)

-- The native calendar also uses LC_TIME, not the UI translation language, to
-- choose its first weekday. glibc locale exposes both the reference day and
-- the offset; do not assume the reference is always Sunday.
if noctalia.commandExists("locale") then
	noctalia.runAsync({ "locale", "first_weekday", "week-1stday" }, function(result)
		if result.exitCode == 0 then
			local offset, reference = result.stdout:match("^%s*(%d+)%s+(%d%d%d%d%d%d%d%d)%s*$")
			local base = reference and day.parse(reference)
			local index = tonumber(offset)
			if base and index and index >= 1 and index <= 7 then
				weekStart = (day.weekday(base) + index - 2) % 7 + 1
				render()
			end
		end
	end)
end
