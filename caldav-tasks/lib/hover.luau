--!nonstrict
-- Keep dense grids quiet while the pointer passes across them. The host owns
-- tooltip placement; only attach the text after a continuous hover.
local M = {}

function M.new(delay)
	return { delay = delay or 2000 }
end

function M.clear(state)
	state.key, state.since, state.ready = nil, nil, false
	state.attachingUntil, state.ignoreCold = nil, nil
end

function M.enter(state, key, now)
	if state.key ~= key then
		M.clear(state)
		state.key, state.since, state.ready = key, now, false
	end
end

function M.leave(state, key)
	if state.key == key then
		M.clear(state)
	end
end

function M.advance(state, now)
	if state.key and not state.ready and now - state.since >= state.delay then
		state.ready = true
		state.attachingUntil, state.ignoreCold = now + 250, state.key
		return true
	elseif state.attachingUntil and now >= state.attachingUntil then
		-- The pointer left while the old target was being replaced. If the
		-- new target never acknowledged entry, do not leave a stale highlight.
		M.clear(state)
		return true
	end
	return false
end

function M.attach(state, key)
	if state.key == key and state.ready then
		state.attachingUntil = nil
	end
end

function M.pending(state)
	return state.key ~= nil and (not state.ready or state.attachingUntil ~= nil)
end

function M.tooltip(state, key, text)
	return state.key == key and state.ready and text or nil
end

return M
