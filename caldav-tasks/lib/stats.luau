--!nonstrict
local day = require("./day.luau")
local tasks = require("./tasks.luau")
local M = {}

function M.year(all, year, today, localDay)
	local first = day.of(year, 1, 1)
	local last = day.of(year, 12, 31)
	local through = math.min(last, today)
	local result = { counts = {}, habits = {}, total = 0, first = first, last = last }
	local habits = {}

	local function mark(item)
		if not item or not item.done or item.cancelled then
			return
		end
		local when = item.checkedDay or (item.checkedAt and localDay(item.checkedAt)) or item.start
		if when and when >= first and when <= through then
			result.counts[when] = (result.counts[when] or 0) + 1
			result.total += 1
		end
	end
	for _, task in ipairs(all) do
		mark(task.base)
		for _, instance in ipairs(task.overrides) do
			mark(instance)
		end
	end

	-- Streaks count successive planned occurrences, not successive days.
	-- For the current year, today's unmarked occurrence does not break a streak
	-- until the day is over. Moved occurrences count on their displayed day.
	local schedule = tasks.range(all, first, through)
	for date = first, through do
		for _, row in ipairs(schedule[date] or {}) do
			if not row.recurring or row.partial then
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

function M.month(all, year, month, today)
	local first = day.of(year, month, 1)
	local last = math.min(today, day.of(year, month, day.daysInMonth(year, month)))
	local total, done = 0, 0
	for _, rows in pairs(tasks.range(all, first, last)) do
		for _, row in ipairs(rows) do
			if not row.partial then
				total += 1
				if row.done then
					done += 1
				end
			end
		end
	end
	return done, total
end

return M
