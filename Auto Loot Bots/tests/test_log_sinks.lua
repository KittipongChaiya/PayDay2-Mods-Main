-- Auto Loot Bots :: unit tests for the log formatters and sinks
--
-- The sink layer is where logging stops being free, so these tests pin down the
-- three properties that keep it from hurting a live game:
--   * the ring buffer is bounded and never grows;
--   * the file sink buffers and rotates, so it cannot fill a disk or stall a frame;
--   * sinks attach and detach purely from settings, so the documented "defaults
--     open no files" claim is enforced rather than asserted in a README.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local F = ALB.log_format
local S = ALB.log_sinks

local function record(over)
	local r = {
		ts = "12:34:56.789", game_t = 12.5, frame = 100, tick = 7,
		sub = "nav", lvl = L.INFO, lvl_name = "INFO",
		bot = "bot1", ai_state = "walk", task = 3, bag = "bag9",
		mission = "loud/escape", msg = "hello",
	}
	for k, v in pairs(over or {}) do r[k] = v end
	return r
end

local function apply(over)
	ALB.settings = ALB.settings or {}
	for _, k in ipairs({ "log_to_file", "log_json", "log_color", "log_ring" }) do
		ALB.settings[k] = false
	end
	ALB.settings.log_level = L.INFO
	ALB.settings.log_subsystems = ""
	ALB.settings.log_ring_size = 8
	ALB.settings.log_file_max_kb = 1
	ALB.settings.log_file_keep = 2
	for k, v in pairs(over or {}) do ALB.settings[k] = v end
	L:configure()
	S:reconfigure()
end

--== text formatter ==========================================================

T.test("the text line carries every structured field", function()
	local line = F.text(record())
	for _, want in ipairs({ "12:34:56.789", "INFO", "nav", "bot1", "walk",
		"bag9", "loud/escape", "hello" }) do
		T.truthy(line:find(want, 1, true), "text line is missing " .. want .. ": " .. line)
	end
end)

T.test("the text line shows the frame and tick counters", function()
	local line = F.text(record({ frame = 4242, tick = 99 }))
	T.truthy(line:find("4242", 1, true), "missing frame: " .. line)
	T.truthy(line:find("99", 1, true), "missing tick: " .. line)
end)

T.test("placeholder fields are rendered compactly rather than omitted", function()
	local line = F.text(record({ bot = "-", bag = "-", task = "-" }))
	T.truthy(line:find("hello", 1, true))
end)

T.test("a legacy record is rendered as its original line, untouched", function()
	local line = F.text(record({ legacy = "[Auto Loot Bots] WARN: careful" }))
	T.eq(line, "[Auto Loot Bots] WARN: careful")
end)

--== colour ==================================================================

T.test("colour is absent unless explicitly requested", function()
	local line = F.text(record({ lvl = L.ERROR, lvl_name = "ERROR" }), false)
	T.falsy(line:find("\27["), "expected no ANSI escape in an uncoloured line")
end)

T.test("colour wraps the line in an ANSI sequence when requested", function()
	local line = F.text(record({ lvl = L.ERROR, lvl_name = "ERROR" }), true)
	T.truthy(line:find("\27[", 1, true), "expected an ANSI escape")
	T.truthy(line:find("\27[0m", 1, true), "expected an ANSI reset")
end)

T.test("each severity gets its own colour", function()
	local err = F.text(record({ lvl = L.ERROR, lvl_name = "ERROR" }), true)
	local warn = F.text(record({ lvl = L.WARN, lvl_name = "WARN" }), true)
	T.truthy(err ~= warn, "ERROR and WARN should not share a colour")
end)

--== JSON formatter ==========================================================

T.test("a json record is a single self-contained object line", function()
	local line = F.json(record())
	T.eq(line:sub(1, 1), "{")
	T.eq(line:sub(-1), "}")
	T.falsy(line:find("\n", 1, true), "a JSON Lines record must not contain a newline")
end)

T.test("json carries the structured fields as keys", function()
	local line = F.json(record())
	for _, want in ipairs({ '"sub":"nav"', '"lvl":"INFO"', '"bot":"bot1"',
		'"bag":"bag9"', '"msg":"hello"', '"frame":100', '"tick":7' }) do
		T.truthy(line:find(want, 1, true), "json is missing " .. want .. ": " .. line)
	end
end)

T.test("json escapes quotes, backslashes and control characters in the message", function()
	local line = F.json(record({ msg = 'he said "hi"\\ then\nleft\ttabbed' }))
	T.truthy(line:find('\\"hi\\"', 1, true), "quotes not escaped: " .. line)
	T.truthy(line:find("\\\\", 1, true), "backslash not escaped: " .. line)
	T.truthy(line:find("\\n", 1, true), "newline not escaped: " .. line)
	T.truthy(line:find("\\t", 1, true), "tab not escaped: " .. line)
	T.falsy(line:find("\n", 1, true), "a raw newline leaked into the record")
end)

T.test("json renders a numeric task id as a number and a missing one as a string", function()
	T.truthy(F.json(record({ task = 42 })):find('"task":42', 1, true))
	T.truthy(F.json(record({ task = "-" })):find('"task":"-"', 1, true))
end)

--== ring buffer =============================================================

T.test("the ring buffer retains records once enabled", function()
	apply({ log_ring = true })
	L:info(L.SUB.nav, nil, "one")
	L:info(L.SUB.nav, nil, "two")
	local tail = S:tail(10)
	T.eq(#tail, 2)
	T.eq(tail[1].msg, "one")
	T.eq(tail[2].msg, "two")
end)

T.test("the ring buffer is bounded and discards the oldest records", function()
	apply({ log_ring = true })
	for i = 1, 20 do L:info(L.SUB.nav, nil, "msg%d", i) end
	local all = S:tail(100)
	T.eq(#all, 8, "ring should hold exactly log_ring_size records")
	T.eq(all[#all].msg, "msg20", "newest record should be last")
	T.eq(all[1].msg, "msg13", "oldest retained record should be the 13th")
end)

T.test("tail(n) returns the newest n records in chronological order", function()
	apply({ log_ring = true })
	for i = 1, 6 do L:info(L.SUB.nav, nil, "m%d", i) end
	local tail = S:tail(3)
	T.eq(#tail, 3)
	T.eq(tail[1].msg, "m4")
	T.eq(tail[3].msg, "m6")
end)

T.test("the ring captures records the console level would hide", function()
	-- The flight recorder exists so a bug report carries detail the player never
	-- saw; it must not be limited by the console threshold.
	apply({ log_ring = true, log_level = L.TRACE })
	L:trace(L.SUB.nav, nil, "deep detail")
	T.eq(S:tail(1)[1].msg, "deep detail")
end)

T.test("disabling the ring detaches it and frees the retained records", function()
	apply({ log_ring = true })
	L:info(L.SUB.nav, nil, "kept")
	apply({ log_ring = false })
	T.eq(#S:tail(10), 0)
	T.falsy(L:has_sink("ring"))
end)

--== settings-driven attachment ==============================================

T.test("default settings attach no file sinks at all", function()
	apply({})
	T.falsy(L:has_sink("file"), "file sink must be off by default")
	T.falsy(L:has_sink("json"), "json sink must be off by default")
end)

T.test("enabling log_to_file attaches the file sink", function()
	apply({ log_to_file = true })
	T.truthy(L:has_sink("file"))
	apply({})
	T.falsy(L:has_sink("file"))
end)

T.test("enabling log_json attaches the json sink", function()
	apply({ log_json = true })
	T.truthy(L:has_sink("json"))
	apply({})
end)

T.test("the console sink is always attached", function()
	apply({})
	T.truthy(L:has_sink("console"))
end)

--== file sink ===============================================================

T.test("the file sink writes records after a flush", function()
	apply({ log_to_file = true })
	L:info(L.SUB.nav, nil, "written to disk")
	S:flush()
	local body = S:_read_log_file()
	T.truthy(body and body:find("written to disk", 1, true), "message not found in the log file")
end)

T.test("the file sink buffers rather than writing every record immediately", function()
	apply({ log_to_file = true })
	S:_truncate_all()
	L:info(L.SUB.nav, nil, "buffered line")
	local before = S:_read_log_file() or ""
	T.falsy(before:find("buffered line", 1, true),
		"a single record should still be sitting in the buffer, not on disk")
	S:flush()
	T.truthy(S:_read_log_file():find("buffered line", 1, true))
end)

T.test("the file sink rotates once it passes the size limit", function()
	apply({ log_to_file = true })
	S:_truncate_all()
	local filler = string.rep("x", 200)
	for i = 1, 40 do
		L:info(L.SUB.nav, nil, "%d %s", i, filler)
		S:flush()
	end
	T.truthy(S:_rotation_count() > 0, "expected at least one rotation past log_file_max_kb")
end)

T.test("rotation keeps no more than log_file_keep generations", function()
	apply({ log_to_file = true })
	S:_truncate_all()
	local filler = string.rep("y", 400)
	for i = 1, 80 do
		L:info(L.SUB.nav, nil, "%d %s", i, filler)
		S:flush()
	end
	T.truthy(S:_rotation_count() > 1, "the run should have rotated repeatedly")
	T.truthy(S:_generation_count() <= ALB.settings.log_file_keep,
		"kept " .. S:_generation_count() .. " generations on disk, limit is " ..
		ALB.settings.log_file_keep)
end)

T.test("a file sink that cannot open its target degrades instead of throwing", function()
	apply({ log_to_file = true })
	local saved = _G.SavePath
	_G.SavePath = "/nonexistent-directory-for-alb-tests/"
	L:info(L.SUB.nav, nil, "into the void")
	S:flush()
	_G.SavePath = saved
	T.truthy(true, "reaching here means no error escaped the sink")
end)

--== teardown ================================================================

T.test("shutdown flushes and detaches every optional sink", function()
	apply({ log_to_file = true, log_json = true, log_ring = true })
	L:info(L.SUB.nav, nil, "final line")
	S:shutdown()
	T.falsy(L:has_sink("file"))
	T.falsy(L:has_sink("json"))
	T.falsy(L:has_sink("ring"))
	T.truthy(L:has_sink("console"), "the console sink survives shutdown")
end)
