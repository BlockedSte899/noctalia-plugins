--!nonstrict
local day = require("./day.luau")
local M = {}
local DAYS = { "MO", "TU", "WE", "TH", "FR", "SA", "SU" }
local INDEX = {}
for i, name in ipairs(DAYS) do
	INDEX[name] = i
end

function M.parse(raw, start)
	if not raw or not start then
		return nil
	end
	local fields = {}
	for _, part in ipairs(string.split(raw:upper(), ";")) do
		local key, value = part:match("^([A-Z]+)=(.+)$")
		if not key or fields[key] or not table.find({ "FREQ", "BYDAY", "BYMONTH", "BYMONTHDAY", "UNTIL", "INTERVAL", "WKST" }, key) then
			return nil
		end
		fields[key] = value
	end
	local freq = fields.FREQ
	if not table.find({ "DAILY", "WEEKLY", "MONTHLY", "YEARLY" }, freq) then
		return nil
	end
	local interval = fields.INTERVAL and tonumber(fields.INTERVAL) or 1
	local untilDay = fields.UNTIL and day.parse(fields.UNTIL)
	local weekStart = fields.WKST and INDEX[fields.WKST] or 1
	if (fields.INTERVAL and not fields.INTERVAL:match("^%d+$")) or not interval or interval < 1 or interval > 10000
		or (fields.UNTIL and not untilDay) or (fields.WKST and not INDEX[fields.WKST])
	then
		return nil
	end
	local _, m, d = day.parts(start)
	if (fields.BYMONTH and (freq ~= "YEARLY" or tonumber(fields.BYMONTH) ~= m))
		or (fields.BYMONTHDAY and ((freq ~= "MONTHLY" and freq ~= "YEARLY") or tonumber(fields.BYMONTHDAY) ~= d))
		or (fields.BYDAY and freq ~= "WEEKLY")
	then
		return nil
	end
	local weekdays = table.create(7, false)
	if fields.BYDAY then
		for _, name in ipairs(string.split(fields.BYDAY, ",")) do
			local index = INDEX[name]
			if not index or weekdays[index] then
				return nil
			end
			weekdays[index] = true
		end
		if not weekdays[day.weekday(start)] then
			return nil
		end
	elseif freq == "WEEKLY" then
		weekdays[day.weekday(start)] = true
	end
	return { freq = freq, interval = interval, untilDay = untilDay, weekStart = weekStart, weekdays = weekdays }
end

function M.matches(rule, start, target)
	if target < start or (rule.untilDay and target > rule.untilDay) then
		return false
	end
	if rule.freq == "DAILY" then
		return (target - start) % rule.interval == 0
	elseif rule.freq == "WEEKLY" then
		local week0 = start - (day.weekday(start) - rule.weekStart) % 7
		return rule.weekdays[day.weekday(target)] == true and ((target - week0) // 7) % rule.interval == 0
	else
		local y1, m1, d1 = day.parts(start)
		local y2, m2, d2 = day.parts(target)
		if rule.freq == "MONTHLY" then
			return d2 == d1 and ((y2 - y1) * 12 + m2 - m1) % rule.interval == 0
		end
		return d2 == d1 and m2 == m1 and (y2 - y1) % rule.interval == 0
	end
end

function M.make(freq, weekdays, start)
	if freq == "ONCE" then
		return nil, start
	elseif freq == "DAILY" or freq == "MONTHLY" or freq == "YEARLY" then
		return "FREQ=" .. freq, start
	elseif freq == "WEEKLY" then
		local names, first = {}, nil
		for i, name in ipairs(DAYS) do
			if weekdays and weekdays[i] then
				table.insert(names, name)
				local candidate = start + (i - day.weekday(start)) % 7
				first = not first and candidate or math.min(first, candidate)
			end
		end
		if first then
			return "FREQ=WEEKLY;BYDAY=" .. table.concat(names, ","), first
		end
	end
	return nil, nil
end

function M.truncate(raw, cutoff)
	local parts = {}
	for _, part in ipairs(string.split(raw, ";")) do
		if not part:upper():match("^UNTIL=") then
			table.insert(parts, part)
		end
	end
	table.insert(parts, "UNTIL=" .. day.ical(cutoff - 1))
	return table.concat(parts, ";")
end

return M
