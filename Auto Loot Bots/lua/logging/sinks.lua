-- Auto Loot Bots :: log sinks (console, flight recorder, rotating file, JSON)
--
-- Sinks are where logging stops being free, so each one is built around the
-- constraint that it must never stall a frame or grow without bound:
--
--   console  the SuperBLT `log()` global. Always attached -- it is the behaviour
--            the mod has always had.
--   ring     a bounded in-memory flight recorder. No I/O at all: one table slot
--            per record, overwritten in a circle. This is what the debug commands
--            dump, so a player's bug report carries the last N events even though
--            they never had file logging on.
--   file     a rotating text log. Buffered: records accumulate and are written in
--            batches, because one io.write per log line during a firefight is
--            exactly the kind of hitch this mod must not introduce.
--   json     the same, in JSON Lines, for automated analysis.
--
-- Which sinks exist is driven entirely from settings via reconfigure(), so the
-- documented promise -- a default install opens no files -- is enforced by code
-- rather than asserted in a README.
--
-- Every file operation is pcall-guarded and feature-tested: SuperBLT permits io
-- under SavePath, but os.rename/os.remove may not be available in every
-- environment, so rotation falls back to truncation when they are missing.

local ALB = _G.AutoLootBots
local L = ALB.logger
local F = ALB.log_format

ALB.log_sinks = ALB.log_sinks or {}
local S = ALB.log_sinks

-- Base name for the file sinks; generations are suffixed (.1, .2, ...). Kept flat
-- in SavePath rather than in a subdirectory, because creating a directory from
-- Lua is not portable across the environments this mod runs in.
S.TEXT_FILE = "auto_loot_bots_log.txt"
S.JSON_FILE = "auto_loot_bots_log.jsonl"

-- Records buffered before an automatic flush. Small enough that a crash loses
-- little, large enough that writes are batched rather than per-line.
S.FLUSH_EVERY = 32

S._ring = S._ring or {}       -- circular record store
S._ring_n = S._ring_n or 0    -- capacity
S._ring_w = S._ring_w or 0    -- total records written (write cursor = w % n)
S._buf = S._buf or {}         -- name -> { lines }
S._rotations = S._rotations or 0

--============================================================================
-- helpers
--============================================================================
local function save_path()
	return rawget(_G, "SavePath") or ""
end

local function has_os(fn)
	local o = rawget(_G, "os")
	return (o and type(o[fn]) == "function") and true or false
end

-- Append `text` to `name`, returning the resulting size in bytes (or nil on
-- failure). Opening in append mode keeps rotation decisions cheap: we never have
-- to read the file back to know how big it is.
local function append(name, text)
	local path = save_path() .. name
    local ok, size = pcall(function()
		local f = io.open(path, "a")
		if not f then return nil end
		f:write(text)
		local pos = f:seek("end")
		f:close()
		return pos
	end)
	if not ok then return nil end
	return size
end

--============================================================================
-- ring buffer (flight recorder)
--============================================================================
function S:ring_reset(capacity)
	self._ring = {}
	self._ring_n = math.max(1, math.floor(tonumber(capacity) or 512))
	self._ring_w = 0
end

function S:ring_push(rec)
	local n = self._ring_n
	if n <= 0 then return end
	self._ring[(self._ring_w % n) + 1] = rec
	self._ring_w = self._ring_w + 1
end

-- The newest `count` records, oldest first. Reading in chronological order is
-- what makes a dump usable: you want to read forwards into the failure.
function S:tail(count)
	local n, w = self._ring_n, self._ring_w
	local held = math.min(w, n)
	count = math.min(tonumber(count) or held, held)
	local out = {}
	for i = count, 1, -1 do
		local idx = ((w - i) % n) + 1
		out[#out + 1] = self._ring[idx]
	end
	return out
end

function S:ring_count()
	return math.min(self._ring_w, self._ring_n)
end

--============================================================================
-- file sinks
--============================================================================
function S:_buffer(name, line)
	local buf = self._buf[name]
	if not buf then
		buf = {}
		self._buf[name] = buf
	end
	buf[#buf + 1] = line
	if #buf >= S.FLUSH_EVERY then self:_flush_one(name) end
end

function S:_flush_one(name)
	local buf = self._buf[name]
	if not buf or #buf == 0 then return end
	local text = table.concat(buf, "\n") .. "\n"
	self._buf[name] = {}
	local size = append(name, text)
	if size then self:_maybe_rotate(name, size) end
end

function S:flush()
	self:_flush_one(S.TEXT_FILE)
	self:_flush_one(S.JSON_FILE)
end

-- Rotate `name` to `name.1`, shuffling older generations down and dropping the
-- oldest. Falls back to truncating in place where os.rename/os.remove are
-- unavailable -- losing history is acceptable; growing without bound is not.
function S:_maybe_rotate(name, size)
	local max_kb = (ALB.settings and tonumber(ALB.settings.log_file_max_kb)) or 512
	if size < max_kb * 1024 then return end
	local keep = math.max(1, (ALB.settings and tonumber(ALB.settings.log_file_keep)) or 3)
	local base = save_path() .. name

	if not (has_os("rename") and has_os("remove")) then
		pcall(function()
			local f = io.open(base, "w")
			if f then f:close() end
		end)
		self._rotations = self._rotations + 1
		return
	end

	pcall(function()
		os.remove(base .. "." .. keep)
		for i = keep - 1, 1, -1 do
			os.rename(base .. "." .. i, base .. "." .. (i + 1))
		end
		os.rename(base, base .. ".1")
	end)
	self._rotations = self._rotations + 1
end

--============================================================================
-- settings-driven attachment
--============================================================================
-- Attach exactly the sinks the current settings ask for. Called at load and from
-- config.lua on every settings change, so toggling a sink in the options menu
-- takes effect immediately without a restart.
function S:reconfigure()
	local s = ALB.settings or {}

	-- console: replace the core's bootstrap sink with the formatter-backed one.
	L:add_sink("console", function(rec)
		local raw = rawget(_G, "log")
		if raw then raw(F.text(rec)) end
	end)

	if s.log_ring then
		local want = math.floor(tonumber(s.log_ring_size) or 512)
		if self._ring_n ~= want then self:ring_reset(want) end
		L:add_sink("ring", function(rec) S:ring_push(rec) end)
	else
		L:remove_sink("ring")
		self:ring_reset(0)
		self._ring_n = 0
	end

	if s.log_to_file then
		L:add_sink("file", function(rec) S:_buffer(S.TEXT_FILE, F.text(rec, false)) end)
	else
		self:_flush_one(S.TEXT_FILE)
		L:remove_sink("file")
	end

	if s.log_json then
		L:add_sink("json", function(rec) S:_buffer(S.JSON_FILE, F.json(rec)) end)
	else
		self:_flush_one(S.JSON_FILE)
		L:remove_sink("json")
	end
end

-- Flush pending writes and detach every optional sink. Called on heist teardown
-- and mod shutdown so nothing is left buffered in memory at the end of a session.
function S:shutdown()
	self:flush()
	L:remove_sink("file")
	L:remove_sink("json")
	L:remove_sink("ring")
	self:ring_reset(0)
	self._ring_n = 0
end

--============================================================================
-- test seams
--============================================================================
-- Used by the headless suite to assert on-disk behaviour without reaching into
-- the sink internals. Harmless at runtime and cheap enough to leave in.
function S:_read_log_file(name)
	local path = save_path() .. (name or S.TEXT_FILE)
	local ok, body = pcall(function()
		local f = io.open(path, "r")
		if not f then return nil end
		local content = f:read("*a")
		f:close()
		return content
	end)
	return ok and body or nil
end

function S:_rotation_count() return self._rotations end

-- How many rotated generations currently exist on disk. This is the number that
-- actually bounds disk usage; _rotation_count only says how often rotation fired.
function S:_generation_count(name)
	name = name or S.TEXT_FILE
	local found, probe = 0, 1
	while probe <= 32 do
		local ok, exists = pcall(function()
			local f = io.open(save_path() .. name .. "." .. probe, "r")
			if not f then return false end
			f:close()
			return true
		end)
		if ok and exists then found = found + 1 end
		probe = probe + 1
	end
	return found
end

function S:_truncate_all()
	self._buf = {}
	self._rotations = 0
	local keep = 8
	pcall(function()
		for _, name in ipairs({ S.TEXT_FILE, S.JSON_FILE }) do
			local f = io.open(save_path() .. name, "w")
			if f then f:close() end
			if has_os("remove") then
				for i = 1, keep do os.remove(save_path() .. name .. "." .. i) end
			end
		end
	end)
end

S:reconfigure()
