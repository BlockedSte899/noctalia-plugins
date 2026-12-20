--!nonstrict
local day = require("./day.luau")
local tasks = require("./tasks.luau")
local M = {}

function M.heatLevel(done, total, percent)
	if done == 0 or total == 0 then return 1 end
	if percent then
		return if done == total then 5 elseif done * 3 >= total * 2 then 4 elseif done * 3 >= total then 3 else 2
	end
	return if done >= 5 then 5 elseif done >= 3 then 4 elseif done == 2 then 3 else 2
end

function M.year(all, year, today, localDay, checkpoint)
	local first = day.of(year, 1, 1)
	local last = day.of(year, 12, 31)
	local through = math.min(last, today)
	local result = { counts = {}, days = {}, habits = {}, months = {}, total = 0, first = first, last = last }
	local habits = {}

	local function mark(item)
		if not item or not item.done or item.cancelled then
			return
		end
		local when = item.checkedDay or (item.checkedAt and localDay(item.checkedAt)) or item.start
		if when and when >= first and when <= through then
			result.counts[when] = (result.counts[when] or 0) + 1
		end
	end
	for _, task in ipairs(all) do
		if checkpoint then checkpoint() end
		mark(task.base)
		for _, instance in ipairs(task.overrides) do
			mark(instance)
		end
	end

	-- Streaks count successive planned occurrences, not successive days.
	-- For the current year, today's unmarked occurrence does not break a streak
	-- until the day is over. Moved occurrences count on their displayed day.
	local schedule = tasks.range(all, first, through, checkpoint)
	local month, monthEnd = 0, first - 1
	for date = first, through do
		if checkpoint then checkpoint() end
		if date > monthEnd then
			month += 1
			monthEnd += day.daysInMonth(year, month)
			result.months[month] = { done = 0, total = 0 }
		end
		local totals = result.months[month]
		-- Weekly activity uses check-off timestamps. Heatmap cells must instead
		-- describe the exact agenda rows that clicking that date will open.
		local rows = schedule[date] or {}
		local done = 0
		for _, row in ipairs(rows) do
			if row.done then done += 1 end
			if row.partial then continue end
			totals.total += 1
			if row.done then totals.done += 1 end
			if not row.recurring then
				continue
			end
			local habit = habits[row.group]
			if not habit then
				habit = { title = row.title, current = 0, best = 0, total = 0 }
				habits[row.group] = habit
			end
			if row.title ~= "" then
				habit.title = row.title
			end
			if row.done then
				habit.current += 1
				habit.best = math.max(habit.best, habit.current)
				habit.total += 1
			elseif date ~= today then
				habit.current = 0
			end
		end
		if #rows > 0 then
			result.days[date] = { done = done, total = #rows }
			result.total += done
		end
	end
	for _, habit in pairs(habits) do
		table.insert(result.habits, habit)
	end
	table.sort(result.habits, function(a, b)
		if a.current ~= b.current then
			return a.current > b.current
		elseif a.best ~= b.best then
			return a.best > b.best
		end
		return a.title < b.title
	end)
	return result
end

return M
