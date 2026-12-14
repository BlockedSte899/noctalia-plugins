--!nonstrict
local day = require("./day.luau")
local ical = require("./ical.luau")
local recur = require("./repeat.luau")
local M = {}

local DATE = ";VALUE=DATE"
local HABIT_ID = "X-NOCTALIA-HABIT-ID"
local DONE_DAY = "X-NOCTALIA-COMPLETED-DATE"

local function propertyDate(node, name)
	local value = ical.get(node, name)
	return day.parse(value)
end

local function title(node)
	local raw = ical.get(node, "SUMMARY")
	return raw and ical.unescape(raw) or ""
end

local function view(node, start, recurrenceId)
	local status = (ical.get(node, "STATUS") or ""):upper()
	local completed = ical.get(node, "COMPLETED")
	return {
		start = start,
		rid = recurrenceId,
		title = title(node),
		done = status == "COMPLETED" or (status == "" and completed ~= nil),
		cancelled = status == "CANCELLED",
		checkedAt = day.timestamp(completed),
		checkedDay = propertyDate(node, DONE_DAY),
	}
end

function M.read(root, url, etag)
	local master, uid
	local overrides, exceptions, extra, excluded = {}, {}, {}, {}
	local unsupported = false
	for _, item in ipairs(root.children) do
		if item.name == "VTODO" and item.children then
			local itemUid = ical.get(item, "UID")
			if not itemUid or itemUid == "" or (uid and uid ~= itemUid) then
				return nil
			end
			uid = itemUid
			local rid, params = ical.get(item, "RECURRENCE-ID")
			if rid then
				local id = day.parse(rid)
				if not id or exceptions[tostring(id)] or ical.hasParam(params, "RANGE") then
					unsupported = true
				else
					local startText, dueText = ical.get(item, "DTSTART"), ical.get(item, "DUE")
					local startDate, dueDate = day.parse(startText), day.parse(dueText)
					unsupported = unsupported or (startText ~= nil and not startDate) or (dueText ~= nil and not dueDate)
					exceptions[tostring(id)] = item
					table.insert(overrides, view(item, startDate or dueDate or id, id))
				end
			elseif master then
				return nil
			else
				master = item
			end
		elseif item.children and item.name ~= "VTIMEZONE" then
			return nil
		end
	end
	if not uid then
		return nil
	end
	local start, raw, rule, base
	local recurring = #overrides > 0
	if master then
		local startText = ical.get(master, "DTSTART")
		local dueText = ical.get(master, "DUE")
		local startDate, dueDate = day.parse(startText), day.parse(dueText)
		raw = ical.get(master, "RRULE")
		recurring = recurring or raw ~= nil or ical.get(master, "RDATE") ~= nil or ical.get(master, "EXDATE") ~= nil
		start = if recurring then startDate else (dueDate or startDate)
		base = view(master, start, start)
		rule = recur.parse(raw, startDate)
		unsupported = unsupported or (raw ~= nil and rule == nil) or not start
			or (startText ~= nil and not startDate) or (dueText ~= nil and not dueDate)
			or (recurring and dueDate ~= nil and (not startDate or dueDate ~= startDate + 1))
			or (recurring and ical.get(master, "DURATION") ~= nil)
			or (recurring and (base.done or base.cancelled))
			or ical.get(master, "ORGANIZER") ~= nil or ical.get(master, "ATTENDEE") ~= nil
		local ruleCount = 0
		for _, prop in ipairs(master.children) do
			if prop.name == "RRULE" then
				ruleCount += 1
			elseif prop.name == "RDATE" or prop.name == "EXDATE" then
				for _, value in ipairs(string.split(prop.value or "", ",")) do
					local date = day.parse(value)
					if date then
						local set = if prop.name == "RDATE" then extra else excluded
						set[tostring(date)] = true
					else
						unsupported = true
					end
				end
			end
		end
		unsupported = unsupported or ruleCount > 1
	end
	if not base and #overrides == 0 then
		return nil
	end
	local recurringMaster = master ~= nil and recurring
	return {
		id = url,
		etag = etag,
		uid = uid,
		group = (master and ical.get(master, HABIT_ID)) or uid,
		base = base,
		recurring = recurring,
		rule = rule,
		extra = extra,
		excluded = excluded,
		overrides = overrides,
		readOnly = unsupported or not master or not etag,
		partial = unsupported,
		canSplit = recurringMaster and rule ~= nil and rule.interval == 1 and not unsupported and etag ~= nil,
	}, { root = root, master = master, exceptions = exceptions, rawRule = raw }
end

function M.isBaseOn(task, date)
	local base = task.base
	if not base or not base.start or base.cancelled or task.excluded[tostring(date)] then
		return false
	end
	return date == base.start or task.extra[tostring(date)] == true or (task.rule ~= nil and recur.matches(task.rule, base.start, date))
end

local function indexOverrides(task)
	local indexed = {}
	for _, item in ipairs(task.overrides) do
		indexed[tostring(item.rid)] = item
	end
	return indexed
end

local function itemOn(task, lookup, date, emit)
	if not lookup[tostring(date)] and M.isBaseOn(task, date) then
		local base = task.base
		emit(task, base, date, date)
	end
end

local function row(task, item, date, rid)
	return {
		id = task.id,
		etag = task.etag,
		date = date,
		rid = rid,
		title = item.title ~= "" and item.title or (task.base and task.base.title) or "",
		done = item.done,
		recurring = task.recurring,
		group = task.group,
		readOnly = task.readOnly,
		partial = task.partial,
		canSplit = task.canSplit,
		rule = task.rule,
	}
end

function M.range(tasks, first, last, checkpoint)
	local byDay = {}
	local function emit(task, item, date, rid)
		local rows = byDay[date] or {}
		table.insert(rows, row(task, item, date, rid))
		byDay[date] = rows
	end
	for _, task in ipairs(tasks) do
		if checkpoint then checkpoint() end
		local lookup = indexOverrides(task)
		local start = task.base and task.base.start
		local stop = task.rule and task.rule.untilDay
		if start and (task.rule or next(task.extra)) then
			-- RDATE may be outside the rule's bounds; add it separately below.
			for date = math.max(first, start), math.min(last, stop or last) do
				if checkpoint and date % 32 == 0 then checkpoint() end
				itemOn(task, lookup, date, emit)
			end
			if stop and stop < start and start >= first and start <= last then
				itemOn(task, lookup, start, emit)
			end
			for key in pairs(task.extra) do
				local date = tonumber(key)
				if date >= first and date <= last and (date < start or (stop and date > stop and date ~= start)) then
					itemOn(task, lookup, date, emit)
				end
			end
		elseif start and start >= first and start <= last then
			itemOn(task, lookup, start, emit)
		end
		for _, item in ipairs(task.overrides) do
			if item.start >= first and item.start <= last and not item.cancelled then
				emit(task, item, item.start, item.rid)
			end
		end
	end
	for _, rows in pairs(byDay) do
		if checkpoint then checkpoint() end
		table.sort(rows, function(a, b)
			if a.done ~= b.done then
				return not a.done
			elseif a.title ~= b.title then
				return a.title < b.title
			elseif a.id ~= b.id then
				return a.id < b.id
			end
			return a.rid < b.rid
		end)
	end
	return byDay
end

function M.timestamp(node, stamp)
	ical.set(node, "DTSTAMP", stamp)
	ical.set(node, "LAST-MODIFIED", stamp)
	local seq = tonumber(ical.get(node, "SEQUENCE") or "0") or 0
	ical.set(node, "SEQUENCE", tostring(math.max(0, seq) + 1))
end

local function clearDone(node)
	ical.set(node, "STATUS", "NEEDS-ACTION")
	ical.set(node, "PERCENT-COMPLETE", nil)
	ical.set(node, "COMPLETED", nil)
	ical.set(node, DONE_DAY, nil)
end

local function setDate(node, date, recurring)
	-- A DATE-only DUE is sufficient for a one-off task. A series needs DTSTART.
	ical.set(node, "DTSTART", recurring and day.ical(date) or nil, DATE)
	ical.set(node, "DUE", not recurring and day.ical(date) or nil, DATE)
	ical.set(node, "DURATION", nil)
end

function M.new(uid, name, date, raw, stamp)
	local root = { name = "VCALENDAR", children = {} }
	ical.set(root, "VERSION", "2.0")
	ical.set(root, "PRODID", "-//Noctalia//CalDAV Tasks//EN")
	local node = { name = "VTODO", children = {} }
	table.insert(root.children, node)
	ical.set(node, "UID", uid)
	ical.set(node, "SUMMARY", ical.escape(name))
	ical.set(node, "CREATED", stamp)
	ical.set(node, "DTSTAMP", stamp)
	ical.set(node, "STATUS", "NEEDS-ACTION")
	setDate(node, date, raw ~= nil)
	ical.set(node, "RRULE", raw)
	return root, node
end

local function shiftDate(node, current, target)
	for _, name in ipairs({ "DTSTART", "DUE" }) do
		local old, params = ical.get(node, name)
		local date = day.parse(old)
		if date then
			ical.set(node, name, day.ical(date + target - current), params)
		end
	end
end

local function instanceFromMaster(master, start, rid)
	local node = ical.clone(master)
	for _, name in ipairs({ "RRULE", "RDATE", "EXDATE" }) do
		ical.set(node, name, nil)
	end
	shiftDate(node, start, rid)
	ical.set(node, "RECURRENCE-ID", day.ical(rid), DATE)
	return node
end

local function mutable(task, resource, rid)
	local detached = resource.exceptions[tostring(rid)]
	if detached then
		return detached
	end
	if not M.isBaseOn(task, rid) then
		return nil
	end
	if not task.recurring then
		return resource.master
	end
	local node = instanceFromMaster(resource.master, task.base.start, rid)
	table.insert(resource.root.children, node)
	return node
end

function M.toggle(task, resource, rid, done, stamp, today)
	if task.readOnly then
		return false
	end
	local node = mutable(task, resource, rid)
	if not node then
		return false
	end
	clearDone(node)
	if done then
		ical.set(node, "STATUS", "COMPLETED")
		ical.set(node, "PERCENT-COMPLETE", "100")
		ical.set(node, "COMPLETED", stamp)
		ical.set(node, DONE_DAY, day.ical(today), DATE)
	elseif task.recurring and M.isBaseOn(task, rid) then
		-- Drop redundant overrides when unchecking; keep moved/renamed instances
		-- and any other properties another client added.
		local expected = instanceFromMaster(resource.master, task.base.start, rid)
		local actual = ical.clone(node)
		for _, clean in ipairs({ expected, actual }) do
			clearDone(clean)
			for _, name in ipairs({ "DTSTAMP", "LAST-MODIFIED", "SEQUENCE" }) do
				ical.set(clean, name, nil)
			end
		end
		if ical.fingerprint(expected) == ical.fingerprint(actual) then
			table.remove(resource.root.children, assert(table.find(resource.root.children, node)))
			return true
		end
	end
	M.timestamp(node, stamp)
	return true
end

function M.edit(task, resource, rid, name, date, raw, stamp)
	if task.readOnly then
		return false
	end
	local node = mutable(task, resource, rid)
	if not node then
		return false
	end
	ical.set(node, "SUMMARY", ical.escape(name))
	if task.recurring then
		local current = propertyDate(node, "DTSTART") or propertyDate(node, "DUE") or rid
		if current ~= date then
			shiftDate(node, current, date)
		end
	elseif raw then
		setDate(node, date, raw ~= nil)
		ical.set(node, "RRULE", raw)
		-- If an already completed one-off becomes a habit, its checkmark stays
		-- on the first date, not on every generated occurrence.
		if task.base.done then
			local instance = assert(mutable({ recurring = true, base = { start = date }, excluded = {}, extra = {} }, resource, date))
			clearDone(node)
			M.timestamp(instance, stamp)
		end
	elseif task.base.start ~= date then
		shiftDate(node, task.base.start, date)
	end
	M.timestamp(node, stamp)
	return true
end

function M.removeOccurrence(task, resource, rid, stamp)
	if task.readOnly or not task.recurring then
		return false
	end
	local node = mutable(task, resource, rid)
	if not node then
		return false
	end
	-- Cancel only this RECURRENCE-ID, including a moved instance. The
	-- resource also holds the master and must not be deleted in this mode.
	clearDone(node)
	ical.set(node, "STATUS", "CANCELLED")
	M.timestamp(node, stamp)
	return true
end

function M.removeFuture(task, resource, cutoff, stamp)
	if task.readOnly or not task.recurring or not task.base or not task.base.start then
		return nil
	end
	if not resource.exceptions[tostring(cutoff)] and not M.isBaseOn(task, cutoff) then
		return nil
	end
	-- "Following" means RECURRENCE-ID order, even for renamed/moved instances.
	-- Preserve all earlier instances, including their completion timestamps.
	local keepPast = task.base.start < cutoff
	for _, item in ipairs(task.overrides) do
		if item.rid < cutoff then
			keepPast = true
		end
	end
	for key in pairs(task.extra) do
		if tonumber(key) < cutoff then
			keepPast = true
		end
	end
	if not keepPast then
		return "delete"
	end
	local master = resource.master
	local stop = task.rule and math.min(cutoff, (task.rule.untilDay or cutoff) + 1)
	ical.set(master, "RRULE", stop and task.base.start < cutoff and recur.truncate(resource.rawRule, stop) or nil)
	for i = #master.children, 1, -1 do
		local prop = master.children[i]
		if prop.name == "RDATE" or prop.name == "EXDATE" then
			local dates = {}
			for _, value in ipairs(string.split(prop.value, ",")) do
				if day.parse(value) < cutoff then
					table.insert(dates, value)
				end
			end
			if #dates == 0 then
				table.remove(master.children, i)
			else
				-- Retain every original property and its parameters, including
				-- multiple RDATE/EXDATE lines produced by other clients.
				master.children[i] = { name = prop.name, params = prop.params, value = table.concat(dates, ",") }
			end
		end
	end
	if task.base.start >= cutoff then
		-- Rare case: earlier RDATEs/overrides precede DTSTART. Keep those without
		-- reintroducing DTSTART itself or writing an invalid UNTIL < DTSTART.
		table.insert(master.children, { name = "EXDATE", params = DATE, value = day.ical(task.base.start) })
	end
	for i = #resource.root.children, 1, -1 do
		local node = resource.root.children[i]
		if node.name == "VTODO" and node ~= master then
			local id = propertyDate(node, "RECURRENCE-ID")
			if id and id >= cutoff then
				table.remove(resource.root.children, i)
			end
		end
	end
	M.timestamp(master, stamp)
	return "update"
end

function M.split(task, resource, rid, uid, name, date, raw, stamp)
	if not task.canSplit or not M.isBaseOn(task, rid) or date < rid then
		return nil, "split_date"
	end
	for key in pairs(resource.exceptions) do
		if tonumber(key) >= rid then
			return nil, "split_overrides"
		end
	end
	for _, set in ipairs({ task.extra, task.excluded }) do
		for key in pairs(set) do
			if tonumber(key) >= rid then
				return nil, "split_overrides"
			end
		end
	end
	local stop = task.rule.untilDay
	if stop and date > stop then
		return nil, "split_date"
	end
	if stop and raw then
		raw ..= ";UNTIL=" .. day.ical(stop)
	end
	local master = resource.master
	if rid == task.base.start and #task.overrides == 0 and not next(task.extra) and not next(task.excluded) then
		ical.set(master, "SUMMARY", ical.escape(name))
		setDate(master, date, raw ~= nil)
		ical.set(master, "RRULE", raw)
		M.timestamp(master, stamp)
		return { previous = resource.root }
	end
	-- Copy the master instead of rebuilding it: descriptions, categories and
	-- alarms still apply to the revised series. Keep old occurrences on the old UID.
	local future = ical.clone(resource.root)
	for i = #future.children, 1, -1 do
		if future.children[i].name == "VTODO" then
			table.remove(future.children, i)
		end
	end
	local node = ical.clone(master)
	table.insert(future.children, node)
	ical.set(node, "UID", uid)
	ical.set(node, HABIT_ID, task.group)
	ical.set(node, "SUMMARY", ical.escape(name))
	ical.set(node, "CREATED", stamp)
	ical.set(node, "SEQUENCE", nil)
	setDate(node, date, raw ~= nil)
	ical.set(node, "RRULE", raw)
	ical.set(node, "RDATE", nil)
	ical.set(node, "EXDATE", nil)
	M.timestamp(node, stamp)
	ical.set(master, "RRULE", recur.truncate(resource.rawRule, rid))
	M.timestamp(master, stamp)
	return { previous = resource.root, future = future }
end

return M
