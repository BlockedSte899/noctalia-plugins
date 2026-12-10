--!nonstrict
local dav = require("../lib/dav.luau")
local day = require("../lib/day.luau")
local ical = require("../lib/ical.luau")
local recur = require("../lib/repeat.luau")
local stats = require("../lib/stats.luau")
local tasks = require("../lib/tasks.luau")
local xml = require("../lib/xml.luau")

local function eq(got, expected)
	assert(got == expected, `expected {tostring(expected)}, got {tostring(got)}`)
end

local function date(value)
	return assert(day.parse(value))
end

local stamp = "20260302T232959Z"
local start = date("2026-02-28")
local march1, march2, march3 = start + 1, start + 2, start + 3
eq(day.parse("20260229"), nil)
eq(day.iso(date("2024-02-28") + 1), "2024-02-29")
eq(day.iso(day.month(date("2024-01-31"), 1)), "2024-02-29")
eq(day.iso(date("2026-12-31") + 1), "2027-01-01")
eq(day.weekday(march2), 1)
eq(day.timestamp("19700101T000000Z"), 0)
eq(day.timestamp("20260302T246001Z"), nil)
local yearly = recur.parse("FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=28", start)
eq(recur.matches(yearly, start, date("2030-02-28")), true)
eq(recur.matches(yearly, start, date("2028-02-29")), false)
local leap = date("2024-02-29")
eq(recur.matches(recur.parse("FREQ=YEARLY", leap), leap, date("2028-02-29")), true)
eq(recur.matches(recur.parse("FREQ=MONTHLY", date("2026-01-31")), date("2026-01-31"), march1), false)
local weekly, first = recur.make("WEEKLY", { true, false, true, false, false, false, false }, start)
eq(weekly, "FREQ=WEEKLY;BYDAY=MO,WE")
eq(first, march2)
eq(recur.matches(recur.parse(weekly, first), first, march3), false)
eq(recur.matches(recur.parse(weekly, first), first, march3 + 1), true)
eq(recur.parse("FREQ=DAILY;COUNT=2", start), nil)
eq(recur.parse("FREQ=DAILY;INTERVAL=0", start), nil)

local name = string.rep("Привычка, \\; 🙂 ", 8)
local root, master = tasks.new("habits", name, start, "FREQ=DAILY", stamp)
ical.set(master, "DESCRIPTION", ical.escape("Keep this, and the newline:\nsecond line"))
table.insert(master.children, { name = "VALARM", children = {} })
local wire = ical.serialize(root)
for line in wire:gmatch("[^\r\n]+") do
	assert(#line <= 75 and utf8.len(line))
end
root = assert(ical.parse(wire))
local object, res = tasks.read(root, "/series.ics", '"v1"')
eq(object.base.title, name)
eq(object.readOnly, false)
eq(tasks.toggle(object, res, start, true, stamp, march2), true)

local function reparse(doc, id)
	return tasks.read(assert(ical.parse(ical.serialize(doc))), id or "/series.ics", '"v2"')
end

object, res = reparse(root)
eq(object.base.done, false)
eq(#object.overrides, 1)
eq(object.overrides[1].done, true)
eq(object.overrides[1].checkedDay, march2)
local schedule = tasks.range({ object }, start, march3)
eq(schedule[start][1].done, true)
eq(schedule[march1][1].done, false)
eq(tasks.edit(object, res, march1, "A moved instance", march2, nil, stamp), true)
object, res = reparse(res.root)
schedule = tasks.range({ object }, start, march3)
eq(schedule[march1], nil)
eq(#schedule[march2], 2)
eq(tasks.split(object, res, march1, "blocked", "Blocked", march1, weekly, stamp), nil)
local split = assert(tasks.split(object, res, march3, "future", "New title", march3 + 1, weekly, stamp))
local past, pastRes = reparse(split.previous)
local future, futureRes = reparse(split.future, "/future.ics")
eq(past.group, future.group)
eq(#past.overrides, 2)
eq(past.rule.untilDay, march3 - 1)
eq(future.base.title, "New title")
eq(ical.get(futureRes.master, "DESCRIPTION"), ical.get(pastRes.master, "DESCRIPTION"))
eq(ical.get(pastRes.master, "RRULE"), "FREQ=DAILY;UNTIL=20260302")
eq(tasks.range({ past, future }, march3, march3)[march3], nil)
eq(tasks.range({ past, future }, march3 + 1, march3 + 1)[march3 + 1][1].title, "New title")
local year = stats.year({ past, future }, 2026, march3 + 1, function() error("saved date takes precedence") end)
eq(year.counts[march2], 1)
eq(year.counts[start], nil)
eq(year.total, 1)
eq(#year.habits, 1)
eq(year.habits[1].best, 1)
eq(year.habits[1].current, 0)
local weeklyObject = tasks.new("weekly", "Read", march2, weekly, stamp)
local habit, habitResource = reparse(weeklyObject, "/book.ics")
assert(tasks.toggle(habit, habitResource, march2, true, stamp, march2))
habit, habitResource = reparse(habitResource.root, "/book.ics")
assert(tasks.toggle(habit, habitResource, march2 + 2, true, stamp, march2 + 2))
habit = reparse(habitResource.root, "/book.ics")
local todayStats = stats.year({ habit }, 2026, march2 + 7, function() return nil end)
eq(todayStats.habits[1].current, 2) -- today's untouched occurrence can still be checked
eq(todayStats.habits[1].best, 2)
local laterStats = stats.year({ habit }, 2026, march2 + 8, function() return nil end)
eq(laterStats.habits[1].current, 0) -- yesterday's missed occurrence broke the streak
eq(laterStats.habits[1].best, 2)
local done, total = stats.month({ past, future }, 2026, 2, march3)
eq(done, 1)
eq(total, 1)
eq(tasks.toggle(past, pastRes, start, false, stamp, march1), true)
past = reparse(pastRes.root)
eq(tasks.range({ past }, start, start)[start][1].done, false)
eq(#past.overrides, 1) -- the moved occurrence remains, the redundant checkmark override does not

local once = tasks.new("once", "Журнал", start, nil, stamp)
local single, singleRes = reparse(once, "/once.ics")
assert(tasks.toggle(single, singleRes, start, true, stamp, march2))
single, singleRes = reparse(singleRes.root, "/once.ics")
assert(tasks.edit(single, singleRes, start, "Now a habit", start, "FREQ=DAILY", stamp))
single = reparse(singleRes.root, "/once.ics")
eq(tasks.range({ single }, start, march1)[start][1].done, true)
eq(tasks.range({ single }, start, march1)[march1][1].done, false)

local deleteRoot = tasks.new("delete", "Keep the rest", start, "FREQ=DAILY", stamp)
local deletable, deleteRes = reparse(deleteRoot, "/delete.ics")
assert(tasks.toggle(deletable, deleteRes, start, true, stamp, march2))
deletable, deleteRes = reparse(deleteRes.root, "/delete.ics")
assert(tasks.edit(deletable, deleteRes, march1, "Moved", march2, nil, stamp))
deletable, deleteRes = reparse(deleteRes.root, "/delete.ics")
assert(tasks.removeOccurrence(deletable, deleteRes, start, stamp))
deletable, deleteRes = reparse(deleteRes.root, "/delete.ics")
eq(deletable.base.cancelled, false)
eq(tasks.range({ deletable }, start, start)[start], nil)
eq(#tasks.range({ deletable }, march2, march2)[march2], 2)
eq(stats.year({ deletable }, 2026, march3, function() return march2 end).total, 0)
assert(tasks.removeOccurrence(deletable, deleteRes, march1, stamp)) -- delete the moved recurrence by its original ID
deletable, deleteRes = reparse(deleteRes.root, "/delete.ics")
eq(tasks.range({ deletable }, march1, march1)[march1], nil)
eq(#tasks.range({ deletable }, march2, march2)[march2], 1)
eq(tasks.range({ deletable }, march2, march2)[march2][1].title, "Keep the rest")
local beforeDelete = ical.fingerprint(deleteRes.root)
eq(tasks.removeOccurrence(deletable, deleteRes, start - 1, stamp), false)
eq(ical.fingerprint(deleteRes.root), beforeDelete)
local deleteOnce = tasks.new("delete-once", "Use DELETE, not cancellation", start, nil, stamp)
local onceTask, onceRes = reparse(deleteOnce)
eq(tasks.removeOccurrence(onceTask, onceRes, start, stamp), false)

local noRule = tasks.new("rule", "An unknown schedule", start, "FREQ=DAILY;COUNT=2", stamp)
local unsupported, unsupportedRes = reparse(noRule)
eq(unsupported.readOnly, true)
eq(unsupported.canSplit, false)
eq(tasks.removeOccurrence(unsupported, unsupportedRes, start, stamp), false)

local sample = assert(xml.parse([=[<?xml version="1.0"?><x:root xmlns:x="urn:test"><b xmlns="DAV:">
<![CDATA[...] ]]> &lt; &#x1f642; &amp; </b><x:c attr="1 &gt; 0"/></x:root>]=]))
eq(sample.ns, "urn:test")
assert(xml.text(xml.child(sample, "DAV:", "b")):find("< 🙂 &", 1, true))
eq(xml.child(sample, "urn:test", "c").attrs.attr, "1 > 0")
eq(xml.parse('<!DOCTYPE a SYSTEM "file:///etc/passwd"><a/>'), nil)
eq(xml.parse("<a>&unknown;</a>"), nil)
eq(xml.parse("<bad></wrong>"), nil)
eq(dav.url("http://example.net/"), nil)
eq(dav.url("http://127.0.0.1:5232/"), "http://127.0.0.1:5232/")
eq(dav.url("https://u:p@example.net/"), nil)
local base = "https://example.net/dav/todo/"
eq(dav.resolve(base, "/dav/todo/a%20b.ics"), base .. "a%20b.ics")
eq(dav.resolve(base, "https://example.net:443/dav/todo/a"), base .. "a")
for _, unsafe in ipairs({ "https://other.net/a", "//other.net/a", "../other", "%2e%2e/other", "a%2fb", "a%252fb" }) do
	eq(dav.resolve(base, unsafe), nil)
end

local namespace = 'xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"'
local function multistatus(path, props)
	return "<d:multistatus " .. namespace .. "><d:response><d:href>" .. path
		.. "</d:href><d:propstat><d:prop>" .. props
		.. "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>"
end
local seen = 0
local client = dav.client(function(method, url, headers, body, cb)
	seen += 1
	if method == "PROPFIND" then
		eq(url, base)
		cb(207, multistatus("/dav/todo/", '<d:resourcetype><c:calendar/></d:resourcetype>'
			.. '<d:displayname>My &amp; Tasks</d:displayname><c:supported-calendar-component-set><c:comp name="VTODO"/></c:supported-calendar-component-set>'))
	elseif method == "REPORT" then
		assert(body:find("VTODO", 1, true))
		cb(207, multistatus("/dav/todo/a.ics", '<d:getetag>"value"</d:getetag><c:calendar-data>'
			.. xml.escape(wire) .. "</c:calendar-data>"))
	elseif method == "PUT" then
		assert(table.find(headers, 'If-Match: "value"'))
		cb(412, "")
	elseif method == "DELETE" then
		eq(url, base .. "a.ics")
		assert(table.find(headers, 'If-Match: "value"'))
		cb(204, "")
	else
		error("unexpected request")
	end
end)
client.discover(base, true, function(found)
	eq(#found, 1)
	eq(found[1].name, "My & Tasks")
	client.fetch(found[1].url, function(resources)
		local item = resources[1]
		eq(item.etag, '"value"')
		eq(item.url, base .. "a.ics")
		eq(ical.fingerprint(assert(ical.parse(item.raw))), ical.fingerprint(assert(ical.parse(wire))))
		client.put(item.url, item.etag, item.raw, function(ok, err)
			eq(ok, false)
			eq(err, "conflict")
		end)
		client.remove(item.url, item.etag, function(ok)
			eq(ok, true)
		end)
		client.remove(item.url, nil, function(ok, err)
			eq(ok, false)
			eq(err, "conflict")
		end)
	end)
end)
eq(seen, 4)

print("CalDAV Tasks model, iCalendar, statistics and DAV tests passed")
