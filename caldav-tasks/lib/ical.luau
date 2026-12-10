--!nonstrict
-- Keep every untouched property and nested component when updating an object.
local M = {}

function M.escape(value)
	return (value:gsub("\\", "\\\\"):gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\n", "\\n"):gsub("[,;]", "\\%0"))
end

function M.unescape(value)
	return (value:gsub("\\(.)", function(c)
		if c == "n" or c == "N" then
			return "\n"
		end
		return c
	end))
end

local function contentLine(line)
	local name, boundary = line:match("^([%w%-]+)()")
	if not name then
		return nil
	end
	local quoted = false
	for i = boundary, #line do
		local c = line:sub(i, i)
		if c == '"' then
			quoted = not quoted
		elseif c == ":" and not quoted then
			return name:upper(), line:sub(boundary, i - 1), line:sub(i + 1)
		end
	end
	return nil
end

function M.parse(raw)
	if type(raw) ~= "string" or #raw > 1024 * 1024 then
		return nil
	end
	raw = raw:gsub("\r\n", "\n"):gsub("\n[ \t]", "")
	local parents, root = {}, nil
	for line in raw:gmatch("[^\n]+") do
		local name, params, value = contentLine(line)
		if not name or #parents > 16 then
			return nil
		end
		local parent = parents[#parents]
		if name == "BEGIN" then
			local node = { name = value:upper(), children = {} }
			if parent then
				table.insert(parent.children, node)
			elseif root or node.name ~= "VCALENDAR" then
				return nil
			else
				root = node
			end
			table.insert(parents, node)
		elseif name == "END" then
			if not parent or parent.name ~= value:upper() then
				return nil
			end
			table.remove(parents)
		elseif parent then
			table.insert(parent.children, { name = name, params = params, value = value, raw = line })
		else
			return nil
		end
	end
	return #parents == 0 and root or nil
end

function M.get(node, name)
	for _, child in ipairs(node.children) do
		if child.name == name and child.value ~= nil then
			return child.value, child.params
		end
	end
	return nil
end

function M.hasParam(params, name)
	return params and params:upper():match(";" .. name .. "=") ~= nil
end

function M.set(node, name, value, params)
	local found
	for i = #node.children, 1, -1 do
		if node.children[i].name == name and node.children[i].value ~= nil then
			table.remove(node.children, i)
			found = i
		end
	end
	if value ~= nil then
		table.insert(node.children, found or #node.children + 1, { name = name, params = params or "", value = value })
	end
end

function M.clone(node)
	local copy = table.clone(node)
	if node.children then
		copy.children = {}
		for _, child in ipairs(node.children) do
			table.insert(copy.children, M.clone(child))
		end
	end
	return copy
end

local function append(lines, line)
	while #line > 75 do
		local last = 75
		-- Fold on a UTF-8 boundary; every continuation includes its leading space.
		while line:byte(last + 1) >= 128 and line:byte(last + 1) < 192 do
			last -= 1
		end
		table.insert(lines, line:sub(1, last))
		line = " " .. line:sub(last + 1)
	end
	table.insert(lines, line)
end

local function write(lines, node)
	if node.children then
		table.insert(lines, "BEGIN:" .. node.name)
		for _, child in ipairs(node.children) do
			write(lines, child)
		end
		table.insert(lines, "END:" .. node.name)
	else
		append(lines, node.raw or (node.name .. node.params .. ":" .. node.value))
	end
end

function M.serialize(root)
	local lines = {}
	write(lines, root)
	return table.concat(lines, "\r\n") .. "\r\n"
end

function M.fingerprint(node)
	if not node.children then
		return node.name .. node.params .. ":" .. node.value
	end
	local members = {}
	for _, child in ipairs(node.children) do
		table.insert(members, M.fingerprint(child))
	end
	table.sort(members)
	return "BEGIN:" .. node.name .. "\n" .. table.concat(members, "\n") .. "\nEND:" .. node.name
end

return M
