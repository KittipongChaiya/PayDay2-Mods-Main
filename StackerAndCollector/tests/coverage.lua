-- Stacker And Collector :: line coverage for the lua/ modules
--
-- Loaded by run_tests.lua when __SNC_COVERAGE is set. start() attaches a line
-- hook that records every line executed inside lua/; report() compares that
-- against the lines it considers reachable and prints a per-file table.
--
-- "Reachable" is a heuristic, the same one LuaCov uses: a line counts if it is
-- not blank, not a comment, and not made up purely of block-closing syntax
-- (end, else, }, ...), none of which the interpreter reports as a line event.
-- The figure is therefore an estimate, but a conservative and stable one.

local Coverage = {
	hits = {},
	root = nil
}

local function normalize(path)
	return (tostring(path):gsub("\\", "/"))
end

function Coverage.start(root)
	Coverage.root = normalize(root) .. "/lua/"

	-- LuaJIT will not emit a line event for a compiled trace, so coverage has to
	-- run interpreted.
	if rawget(_G, "jit") and jit.off then
		jit.off()
	end

	debug.sethook(function(_, line)
		local info = debug.getinfo(2, "S")

		if not info or not info.source then
			return
		end

		local source = normalize(info.source):gsub("^@", "")

		if source:find(Coverage.root, 1, true) then
			local file = source:sub(#Coverage.root + 1)
			local lines = Coverage.hits[file]

			if not lines then
				lines = {}
				Coverage.hits[file] = lines
			end

			lines[line] = true
		end
	end, "l")
end

function Coverage.stop()
	debug.sethook()
end

local BLOCK_ONLY = {
	["end"] = true,
	["end)"] = true,
	["end,"] = true,
	["end)."] = true,
	["else"] = true,
	["}"] = true,
	["},"] = true,
	["})"] = true,
	["until"] = true,
	["do"] = true,
	["then"] = true,
	["return"] = true
}

local function reachable_lines(path)
	local file = io.open(path, "r")

	if not file then
		return nil
	end

	local lines = {}
	local number = 0
	local in_block_comment = false

	for text in file:lines() do
		number = number + 1

		local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")

		if in_block_comment then
			if trimmed:find("%]%]") then
				in_block_comment = false
			end
		elseif trimmed == "" or trimmed:sub(1, 2) == "--" then
			if trimmed:sub(1, 4) == "--[[" then
				in_block_comment = true
			end
		elseif not BLOCK_ONLY[trimmed] then
			lines[number] = true
		end
	end

	file:close()

	return lines
end

function Coverage.report(root, files)
	local total_reachable = 0
	local total_hit = 0

	io.write("\ncoverage (lua/)\n")
	io.write("---------------------------------------------\n")

	for _, file in ipairs(files) do
		local reachable = reachable_lines(root .. "/lua/" .. file)

		if reachable then
			local hits = Coverage.hits[file] or {}
			local count, hit = 0, 0
			local missed = {}

			for line in pairs(reachable) do
				count = count + 1

				if hits[line] then
					hit = hit + 1
				else
					missed[#missed + 1] = line
				end
			end

			total_reachable = total_reachable + count
			total_hit = total_hit + hit

			table.sort(missed)

			local shown = {}

			for i = 1, math.min(8, #missed) do
				shown[i] = missed[i]
			end

			io.write(string.format("  %-14s %3d/%-3d  %5.1f%%%s\n", file, hit, count, count > 0 and hit / count * 100 or 100, #missed > 0 and ("   missed: " .. table.concat(shown, ",") .. (#missed > 8 and ",..." or "")) or ""))
		end
	end

	local percent = total_reachable > 0 and total_hit / total_reachable * 100 or 100

	io.write("---------------------------------------------\n")
	io.write(string.format("  %-14s %3d/%-3d  %5.1f%%\n", "TOTAL", total_hit, total_reachable, percent))
	io.write("---------------------------------------------\n")

	return percent
end

return Coverage
