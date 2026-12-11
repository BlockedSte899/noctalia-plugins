--!nonstrict
-- Noctalia 5.6 exposes wheel input on ui.scroll, but not plain containers.
-- A small leading/trailing inset adapts that input without visibly moving
-- the calendar. A revealKey returns to the leading inset after each month.
-- Programmatic recenter callbacks must never be mistaken for user input.
local M = {}
M.padding = 1
-- The native ScrollView reserves this much space above and below its viewport.
-- Its content must fit the *inner* height, not the full control height; otherwise
-- the calendar itself becomes scrollable and its date header can be clipped.
M.viewportPadding = 8

function M.new()
	return { revision = 0, armed = false }
end

function M.reset(state)
	state.revision += 1
	state.armed = false
end

function M.input(state, offset, maximum)
	offset, maximum = tonumber(offset), tonumber(maximum)
	if not offset or not maximum or maximum <= 0 then
		return nil
	end
	-- The body can measure taller than its nominal height with a larger font.
	-- revealKey aligns its *start*, not the middle of the entire scroll range.
	local center = math.min(M.padding, maximum / 2)
	if math.abs(offset - center) < center * 0.08 then
		state.armed = true
		return nil
	end
	if not state.armed or math.abs(offset - center) < center * 0.2 then
		return nil
	end
	M.reset(state)
	return offset > center and 1 or -1
end

return M
