-- Enhanced Stealth AI -- test support: minimal JSON decoder.
--
-- menu/enhanced_stealth_ai.json is consumed by SuperBLT's json.decode and then
-- walked field by field (MenuHelper.lua, the MenuManagerPopulateCustomMenus
-- closure). A test that asserts against that contract has to see the same
-- structure BLT sees, so it needs a real parse -- substring matching on the raw
-- text is what let a menu that binds to nothing pass a full green suite.
--
-- Scope is deliberately the subset the file uses: objects, arrays, strings,
-- numbers, true/false/null. Test-only; the mod itself never parses JSON.

local J = {}

local ESCAPES = {
	n = "\n", t = "\t", r = "\r", b = "\b", f = "\f",
	['"'] = '"', ["\\"] = "\\", ["/"] = "/",
}

local decode_value

local function fail(text, pos, what)
	local line = 1
	for _ in text:sub(1, pos):gmatch("\n") do line = line + 1 end
	error(string.format("json: %s at line %d (offset %d)", what, line, pos), 0)
end

local function skip_ws(text, pos)
	local _, last = text:find("^[ \t\r\n]*", pos)
	return last + 1
end

local function decode_string(text, pos)
	pos = pos + 1 -- opening quote
	local parts = {}
	while true do
		local c = text:sub(pos, pos)
		if c == "" then fail(text, pos, "unterminated string") end
		if c == '"' then return table.concat(parts), pos + 1 end
		if c == "\\" then
			local esc = text:sub(pos + 1, pos + 1)
			if ESCAPES[esc] then
				parts[#parts + 1] = ESCAPES[esc]
				pos = pos + 2
			elseif esc == "u" then
				-- No codepoint in this file needs decoding; keep the escape intact
				-- rather than mangling it.
				parts[#parts + 1] = text:sub(pos, pos + 5)
				pos = pos + 6
			else
				fail(text, pos, "bad escape '\\" .. esc .. "'")
			end
		else
			parts[#parts + 1] = c
			pos = pos + 1
		end
	end
end

local function decode_number(text, pos)
	local literal = text:match("^%-?%d+%.?%d*[eE]?[-+]?%d*", pos)
	if not literal or literal == "" then fail(text, pos, "malformed number") end
	local n = tonumber(literal)
	if not n then fail(text, pos, "malformed number '" .. literal .. "'") end
	return n, pos + #literal
end

local function decode_array(text, pos)
	local out = {}
	pos = skip_ws(text, pos + 1)
	if text:sub(pos, pos) == "]" then return out, pos + 1 end
	while true do
		local value
		value, pos = decode_value(text, pos)
		out[#out + 1] = value
		pos = skip_ws(text, pos)
		local c = text:sub(pos, pos)
		if c == "]" then return out, pos + 1 end
		if c ~= "," then fail(text, pos, "expected ',' or ']' in array") end
		pos = skip_ws(text, pos + 1)
	end
end

local function decode_object(text, pos)
	local out = {}
	pos = skip_ws(text, pos + 1)
	if text:sub(pos, pos) == "}" then return out, pos + 1 end
	while true do
		if text:sub(pos, pos) ~= '"' then fail(text, pos, "expected a string key") end
		local key
		key, pos = decode_string(text, pos)
		pos = skip_ws(text, pos)
		if text:sub(pos, pos) ~= ":" then fail(text, pos, "expected ':' after key '" .. key .. "'") end
		pos = skip_ws(text, pos + 1)

		local value
		value, pos = decode_value(text, pos)
		out[key] = value

		pos = skip_ws(text, pos)
		local c = text:sub(pos, pos)
		if c == "}" then return out, pos + 1 end
		if c ~= "," then fail(text, pos, "expected ',' or '}' in object") end
		pos = skip_ws(text, pos + 1)
	end
end

decode_value = function(text, pos)
	pos = skip_ws(text, pos)
	local c = text:sub(pos, pos)
	if c == "{" then return decode_object(text, pos) end
	if c == "[" then return decode_array(text, pos) end
	if c == '"' then return decode_string(text, pos) end
	if text:sub(pos, pos + 3) == "true" then return true, pos + 4 end
	if text:sub(pos, pos + 4) == "false" then return false, pos + 5 end
	if text:sub(pos, pos + 3) == "null" then return J.null, pos + 4 end
	if c:match("[%-%d]") then return decode_number(text, pos) end
	fail(text, pos, "unexpected character '" .. c .. "'")
end

-- Sentinel for JSON null, so "key absent" stays distinguishable from "key present
-- and null". options.json has no nulls, but the distinction is what the presence
-- assertions rely on.
J.null = setmetatable({}, { __tostring = function() return "null" end })

function J.decode(text)
	if type(text) ~= "string" then error("json: expected a string", 2) end
	local value, pos = decode_value(text, 1)
	pos = skip_ws(text, pos)
	if pos <= #text then fail(text, pos, "trailing content after the top-level value") end
	return value
end

return J
