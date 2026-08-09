-- Dynamic Negotiation System :: the engine boundary
--
-- The ONLY module that reads live game state. Everything downstream of it --
-- weights, value, policy -- is pure and takes the table this builds. A test
-- enforces that boundary, because it is what makes the mod's judgement verifiable
-- without the game running.
--
-- Every read goes through util.call, so a method that is missing (a different game
-- build, a different GroupAI state, another mod) or that throws yields nil rather
-- than propagating. Losing an OPTIONAL input costs that input; losing the hostage
-- headcount -- the one thing the mod cannot work without -- marks the snapshot
-- inert, and an inert snapshot always evaluates to zero leverage, which is exactly
-- vanilla behaviour.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local SN = {}
DNS.snapshot = SN

-- An inert snapshot: structurally complete, so every consumer can read it without
-- nil checks, and worth exactly zero leverage.
local function inert_snapshot()
	return {
		inert = true,
		counts = { civilian = 0, police = 0, converted = 0, specials = nil },
		custody = 0,
		crew_size = 4,
		assault_number = 0,
		downs = 0,
		drama_zone = "low",
		difficulty = 0,
		spent = 0,
		whisper = false,
		hunt = false,
		assault_disabled = false,
	}
end

SN.inert = inert_snapshot

local function count_pairs(t)
	if type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

-- Turn the hostage registry into per-unit-type counts, capped by the engine's own
-- police-hostage headcount.
--
-- The registry is maintained from on_hostage_state, which can miss an entry if a
-- hostage leaves the world without the hook firing. The engine's headcount is
-- authoritative, so a stale registry can never inflate the pool -- it can only
-- describe, in more detail, hostages the engine already agrees exist.
--
-- The cap is applied in sorted name order so the result is deterministic: pairs()
-- order is not, and a non-deterministic snapshot would make the levers jitter.
local function specials_from_registry(registry, police_count)
	if type(registry) ~= "table" or police_count <= 0 then return nil end

	local by_type, any = {}, false
	for _, record in pairs(registry) do
		if type(record) == "table" and record.police and type(record.tweak) == "string" then
			by_type[record.tweak] = (by_type[record.tweak] or 0) + 1
			any = true
		end
	end
	if not any then return nil end

	local names = {}
	for name in pairs(by_type) do names[#names + 1] = name end
	table.sort(names)

	local out, budget = nil, police_count
	for _, name in ipairs(names) do
		if budget <= 0 then break end
		local take = by_type[name]
		if take > budget then take = budget end
		out = out or {}
		out[name] = take
		budget = budget - take
	end
	return out
end

-- Build the snapshot from an environment of already-resolved engine objects.
-- Taking them as arguments rather than reaching for `managers` is what lets the
-- whole degradation matrix be tested with stand-ins.
function SN.build(env)
	if type(env) ~= "table" then return inert_snapshot() end

	local s = inert_snapshot()
	s.spent = U.clamp(env.spent, 0, 1)

	-- A client never runs this logic (the host is authoritative for GroupAI), and
	-- Skirmish drives assaults from its own wave system.
	if env.is_host == false or env.skirmish then return s end

	local state = env.state
	if not state then return s end

	-- The hostage headcount is the one mandatory input. Its absence means this is
	-- not a GroupAI state the mod understands.
	local hostages = U.call(state, "hostage_count")
	if not U.is_finite(hostages) then return s end
	if hostages < 0 then hostages = 0 end

	local police = U.num(U.call(state, "police_hostage_count"), 0)
	if police < 0 then police = 0 end
	if police > hostages then police = hostages end

	s.counts.civilian = hostages - police
	s.counts.police = police
	s.counts.converted = count_pairs(U.call(state, "all_converted_enemies"))
	s.counts.specials = specials_from_registry(env.registry, police)

	local trade = env.trade
	s.custody = U.num(trade and U.call(trade, "num_in_trade_queue"), 0)
	if s.custody < 0 then s.custody = 0 end

	local players = count_pairs(U.call(state, "all_player_criminals"))
	s.crew_size = math.max(1, players + s.custody)

	s.assault_number = U.num(U.get(state, "_assault_number"), 0)
	s.downs = U.num(U.get(state, "_downs_during_assault"), 0)
	s.drama_zone = U.get(state, "_drama_data", "zone") or "low"

	-- _difficulty_value is the engine's own normalised 0..1 mission difficulty, so
	-- it needs no table lookup and no knowledge of difficulty names.
	--
	-- An unreadable value falls back to 1 (hardest), not 0. Every other optional read
	-- here degrades toward less mod; defaulting this one to 0 would mean "easiest",
	-- which selects difficulty_mul_low -- the MAXIMUM relief -- and would hand a
	-- Death Sentence lobby full Normal-difficulty treatment on a missing field.
	s.difficulty = U.clamp(U.num(U.get(state, "_difficulty_value"), 1), 0, 1)

	s.whisper = U.call(state, "whisper_mode") and true or false
	s.hunt = U.get(state, "_hunt_mode") and true or false
	s.assault_disabled = U.get(state, "_task_data", "assault", "disabled") and true or false

	s.inert = false
	return s
end

-- Resolve the live engine objects the builder needs. Guarded end to end: with no
-- game present (or mid-load, before the managers exist) every field is simply nil
-- and build() returns an inert snapshot.
function SN.env(registry, spent)
	local managers = rawget(_G, "managers")
	local network = rawget(_G, "Network")

	local state = nil
	local groupai = managers and managers.groupai
	if groupai then state = U.call(groupai, "state") end

	local skirmish = false
	if managers and managers.skirmish then
		skirmish = U.call(managers.skirmish, "is_skirmish") and true or false
	end

	return {
		state = state,
		trade = managers and managers.trade or nil,
		registry = registry,
		spent = spent,
		is_host = (network and U.call(network, "is_server")) and true or false,
		skirmish = skirmish,
	}
end
