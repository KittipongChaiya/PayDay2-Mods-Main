-- Civilian Intelligence :: the performance budget
--
-- Each event the mod handles is cheap -- a lazy decay, an appraisal and a decision,
-- all of it plain arithmetic on a fixed-size record. But the NUMBER of events in one
-- frame is not bounded by anything the mod controls: a single explosion alerts every
-- civilian in earshot simultaneously, and vanilla will happily do that repeatedly.
--
-- So there is a ceiling, and above it the layer degrades to pass-through -- exactly
-- vanilla -- for the remainder of that frame.
--
-- IT DEGRADES, IT DOES NOT QUEUE. Deferring the excess to the next frame would only
-- move the spike, and would make a civilian react to something a frame after the
-- fact for reasons no player could observe. Dropping the work is honest: those
-- civilians simply behave as vanilla's for that instant.
--
-- Frames are identified by the game time, which is constant within a frame and
-- changes between them. That needs no engine access at all -- the caller passes the
-- time it already had.
--
-- Pure Lua: no engine, no globals.

local CI = _G.CivilianIntelligence
local U = CI.util

local B = {}
CI.budget = B

local ceiling = 32
local frame_t = nil
local spent = 0
local overruns = 0
local reported_this_frame = false

-- Set the ceiling and clear every counter. Called at heist start and whenever the
-- setting changes.
function B.reset(limit)
	-- A ceiling below one would disable the mod outright, which is what the master
	-- switch is for -- so at least one event per frame is always allowed.
	ceiling = math.floor(U.clamp(limit, 1, 4096))
	frame_t = nil
	spent = 0
	overruns = 0
	reported_this_frame = false
end

-- Claim one event's worth of budget at game time `t`. Returns true when there is
-- room, false when this frame is already full.
function B.take(t)
	local now = U.num(t, frame_t)

	-- Any change of time -- forwards or backwards -- is a new frame. Treating a
	-- backwards step as "still the same exhausted frame" would let a host rejoin or
	-- a paused timer wedge the mod shut for the rest of the heist.
	if now ~= frame_t then
		frame_t = now
		spent = 0
		reported_this_frame = false
	end

	if spent >= ceiling then
		if not reported_this_frame then
			overruns = overruns + 1
			reported_this_frame = true
			-- Once per frame at most: the whole point is not to make a busy frame
			-- worse, and a log line per refused event would do exactly that.
			CI.log:debug("frame budget of %d exhausted; civilians fall back to vanilla", ceiling)
		end
		return false
	end

	spent = spent + 1
	return true
end

-- Events processed in the current frame.
function B.spent() return spent end

-- Frames that hit the ceiling since the last reset. Surfaced by the selftest: a
-- number that climbs steadily means the budget is set too low for this heist.
function B.overruns() return overruns end

function B.limit() return ceiling end
