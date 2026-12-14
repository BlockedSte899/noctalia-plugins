--!nonstrict
-- Integer UTC day numbers represent calendar dates, not local midnights.
local M = {}
local MONTH_START = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }
local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
local DAY_SECONDS = 86400

local function leap(y)
	return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)
end

function M.daysInMonth(y, m)
	return MONTH_DAYS[m] + (m == 2 and leap(y) and 1 or 0)
end

local function beforeYear(y)
	y -= 1
	return 365 * y + y // 4 - y // 100 + y // 400
end

local EPOCH = beforeYear(1970)

function M.of(y, m, d)
	if not y or not m or not d or y < 1 or y > 9999 or m < 1 or m > 12 or d < 1 or d > M.daysInMonth(y, m) then
		return nil
	end
	return beforeYear(y) - EPOCH + MONTH_START[m] + (m > 2 and leap(y) and 1 or 0) + d - 1
end

function M.parts(day)
	-- Approximate first, then correct across leap years and year boundaries.
	local absolute = day + EPOCH
	-- A Gregorian 400-year cycle has exactly 146097 days.
	local y = (absolute * 400) // 146097 + 1
	while beforeYear(y) > absolute do
		y -= 1
	end
	while beforeYear(y + 1) <= absolute do
		y += 1
	end
	local rest = absolute - beforeYear(y)
	if leap(y) then
		if rest == 59 then return y, 2, 29 end
		if rest > 59 then rest -= 1 end
	end
	-- Months have at most 31 days; the estimate is at most one month early.
	local m = rest // 31 + 1
	if m < 12 and rest >= MONTH_START[m + 1] then m += 1 end
	return y, m, rest - MONTH_START[m] + 1
end

function M.parse(value)
	if type(value) ~= "string" then
		return nil
	end
	local y, m, d = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
	if not y then
		y, m, d = value:match("^(%d%d%d%d)(%d%d)(%d%d)$")
	end
	return M.of(tonumber(y), tonumber(m), tonumber(d))
end

function M.iso(day)
	return string.format("%04d-%02d-%02d", M.parts(day))
end

function M.ical(day)
	return string.format("%04d%02d%02d", M.parts(day))
end

function M.weekday(day)
	return (day + 3) % 7 + 1 -- Monday = 1
end

function M.month(day, delta)
	local y, m, d = M.parts(day)
	local index = y * 12 + m - 1 + delta
	y, m = index // 12, index % 12 + 1
	return M.of(y, m, math.min(d, M.daysInMonth(y, m)))
end

function M.timestamp(value)
	if type(value) ~= "string" then
		return nil
	end
	local date, h, m, s = value:match("^(%d%d%d%d%d%d%d%d)T(%d%d)(%d%d)(%d%d)Z$")
	local day = M.parse(date)
	if not day or tonumber(h) > 23 or tonumber(m) > 59 or tonumber(s) > 60 then
		return nil
	end
	return day * DAY_SECONDS + tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s)
end

return M
