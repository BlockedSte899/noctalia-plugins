--!nonstrict
-- Small, namespace-aware XML reader for DAV Multi-Status. No DTDs or entity
-- expansion: only XML's built-in and numeric character references are accepted.
local M = {}
local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

local function decode(value)
	local out, at = {}, 1
	while true do
		local begin = value:find("&", at, true)
		if not begin then
			table.insert(out, value:sub(at))
			return table.concat(out)
		end
		table.insert(out, value:sub(at, begin - 1))
		local last = value:find(";", begin + 1, true)
		if not last or last - begin > 16 then
			return nil
		end
		local entity = value:sub(begin + 1, last - 1)
		local text = ENTITIES[entity]
		if not text then
			local hex = entity:match("^#x(%x+)$")
			local decimal = entity:match("^#(%d+)$")
			local cp = if hex then tonumber(hex, 16) elseif decimal then tonumber(decimal) else nil
			if not cp or (cp < 32 and cp ~= 9 and cp ~= 10 and cp ~= 13)
				or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) or cp == 0xFFFE or cp == 0xFFFF
			then
				return nil
			end
			text = utf8.char(cp)
		end
		table.insert(out, text)
		at = last + 1
	end
end

local function qualified(name)
	local prefix, localName = name:match("^([%w_.%-]+):([%w_.%-]+)$")
	if prefix then
		return prefix, localName
	elseif name:match("^[%w_.%-]+$") then
		return "", name
	end
	return nil
end

function M.parse(raw, checkpoint)
	if type(raw) ~= "string" or #raw > 16 * 1024 * 1024 then
		return nil
	end
	raw = raw:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")
	local scopes, stack, root, pos = {}, {}, nil, 1
	local nodes = 0
	while pos <= #raw do
		if checkpoint then
			checkpoint()
		end
		local parent = stack[#stack]
		local tag = raw:find("<", pos, true) or (#raw + 1)
		if tag > pos then
			local text = raw:sub(pos, tag - 1)
			if parent then
				local unescaped = decode(text)
				if not unescaped then
					return nil
				end
				table.insert(parent.text, unescaped)
			elseif text:find("%S") then
				return nil
			end
		end
		if tag > #raw then
			break
		elseif raw:sub(tag, tag + 3) == "<!--" or raw:sub(tag, tag + 1) == "<?" then
			local comment = raw:sub(tag + 1, tag + 1) == "!"
			local _, stop = raw:find(comment and "-->" or "?>", tag + (comment and 4 or 2), true)
			if not stop then
				return nil
			end
			pos = stop + 1
		elseif raw:sub(tag, tag + 8) == "<![CDATA[" then
			local first, stop = raw:find("]]>", tag + 9, true)
			if not parent or not stop then
				return nil
			end
			table.insert(parent.text, raw:sub(tag + 9, first - 1))
			pos = stop + 1
		elseif raw:sub(tag, tag + 1) == "<!" then
			return nil
		elseif raw:sub(tag, tag + 1) == "</" then
			local name, after = raw:match("^</([%w_:%.%-]+)%s*>()", tag)
			if not parent or name ~= parent.qualified then
				return nil
			end
			table.remove(stack)
			table.remove(scopes)
			pos = after
		else
			local full, at = raw:match("^<([%w_:%.%-]+)()", tag)
			if not full or #stack >= 32 or nodes >= 120000 then
				return nil
			end
			local prefix, name = qualified(full)
			if not prefix then
				return nil
			end
			local scope = scopes[#scopes] and table.clone(scopes[#scopes]) or { xml = "http://www.w3.org/XML/1998/namespace" }
			local attrs, closed = {}, false
			while true do
				at = raw:match("^%s*()", at)
				local endTag = raw:match("^(/?>)", at)
				if endTag then
					pos = at + #endTag
					closed = endTag == "/>"
					break
				end
				local attr, quote, valueAt = raw:match("^([%w_:%.%-]+)%s*=%s*(['\"])()", at)
				if not attr or attrs[attr] ~= nil then
					return nil
				end
				local stop = raw:find(quote, valueAt, true)
				if not stop then
					return nil
				end
				local value = decode(raw:sub(valueAt, stop - 1))
				if not value then
					return nil
				end
				attrs[attr] = value
				if attr == "xmlns" then
					scope[""] = value
				else
					local declaration = attr:match("^xmlns:([%w_.%-]+)$")
					if declaration then
						scope[declaration] = value
					end
				end
				at = stop + 1
			end
			if prefix ~= "" and not scope[prefix] then
				return nil
			end
			local node = { name = name, ns = scope[prefix] or "", qualified = full, attrs = attrs, text = {}, children = {} }
			nodes += 1
			if parent then
				table.insert(parent.children, node)
			elseif root then
				return nil
			else
				root = node
			end
			if not closed then
				table.insert(scopes, scope)
				table.insert(stack, node)
			end
		end
	end
	return #stack == 0 and root or nil
end

function M.child(node, ns, name)
	if node then
		for _, child in ipairs(node.children) do
			if child.name == name and child.ns == ns then
				return child
			end
		end
	end
	return nil
end

function M.text(node)
	return node and table.concat(node.text) or nil
end

function M.escape(value)
	return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&apos;"))
end

return M
