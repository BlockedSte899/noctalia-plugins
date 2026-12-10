--!nonstrict
local shared = require("./lib/shared.luau")
local tasks = require("./lib/tasks.luau")

local snapshot = noctalia.state.get(shared.snapshot) or {}
local status = noctalia.state.get(shared.status) or {}
local lastDay

local function render()
	local today = shared.today()
	lastDay = today
	barWidget.setGlyph("calendar-check")
	barWidget.setGlyphColor(status.phase == "error" and "error" or "primary", "script")
	if not snapshot.url then
		barWidget.setText("")
		barWidget.setTooltip(noctalia.tr("app.title"))
		return
	end
	local remaining, done = 0, 0
	for _, row in ipairs(tasks.range(snapshot.tasks, today, today)[today] or {}) do
		if row.done then
			done += 1
		else
			remaining += 1
		end
	end
	barWidget.setText(tostring(remaining))
	local tooltip = noctalia.tr("bar.tooltip", { left = remaining, done = done })
	if status.phase == "error" then
		tooltip ..= "\n" .. noctalia.tr("state.stale")
	end
	barWidget.setTooltip(tooltip)
end

noctalia.state.watch(shared.snapshot, function(value)
	snapshot = value or {}
	render()
end)
noctalia.state.watch(shared.status, function(value)
	status = value or {}
	render()
end)

function update()
	if shared.today() ~= lastDay then
		render()
	end
end

function onClick()
	noctalia.togglePanel(shared.panel)
end

noctalia.setUpdateInterval(15000)
render()
