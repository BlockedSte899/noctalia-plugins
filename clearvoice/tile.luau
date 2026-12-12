return function(channel, icon, title)
	local function render(s)
		s = s or {}
		local active = s[channel] or (channel == "both" and (s.input or s.output))
		local metric = noctalia.getConfig("metric")
		local label = title
		local error = s[channel .. "_error"] or (channel == "both" and s.error)
			or (s.error and not s.input_error and not s.output_error)
		if s.cleaning or s.stopped then
			label = noctalia.tr(s.cleaning and "cleaning" or "stopped")
		elseif s.preparing then
			label = noctalia.tr("preparing")
		elseif error then
			label = noctalia.tr("error")
		elseif active and s.gpu_error then
			label = "CPU (!)"
		elseif active and s.gpu_loading then
			label = "CPU → GPU"
		elseif active then
			local stats = s[channel .. "_stats"] or {}
			if metric == "cpu" then
				label = string.format("CPU %.1f%%", s.cpu or 0)
			elseif metric == "ms" then
				label = string.format("%.1f ms", stats.ms or 0)
			elseif metric == "level" then
				label = string.format("%d→%d%%", stats.before or 0, stats.after or 0)
			elseif metric == "block" then
				label = tostring(s.block) .. " ms"
			elseif metric == "engine" then
				label = s.engine or title
			end
		end
		shortcut.setIcon(icon)
		shortcut.setLabel(label)
		shortcut.setActive(active == true and not error)
	end
	noctalia.state.watch("status", render)
	render(noctalia.state.get("status"))
	local function click()
		noctalia.state.set("toggle", { channel = channel, time = os.clock() })
	end
	return click, function()
		local named = noctalia.getConfig("microphone") == "named" or noctalia.getConfig("speakers") == "named"
		if named and noctalia.getConfig("storage") == "run" then
			noctalia.togglePanel("blockedste899/clearvoice:devices")
		else
			noctalia.openSettings()
		end
	end
end
