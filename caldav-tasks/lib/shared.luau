--!nonstrict
local day = require("./day.luau")
local M = {
	snapshot = "caldav_tasks.snapshot",
	status = "caldav_tasks.status",
	command = "caldav_tasks.command",
	result = "caldav_tasks.result",
	panel = "blockedste899/caldav-tasks:agenda",
}

function M.today()
	return assert(day.parse(noctalia.formatTime("%Y-%m-%d")))
end

function M.trim(value)
	return (value:match("^%s*(.-)%s*$"))
end

return M
