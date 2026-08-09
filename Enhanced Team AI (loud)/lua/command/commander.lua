-- Enhanced Team AI (loud) :: the commander
--
-- Pure, and the only place the crew is reasoned about as a crew. Vanilla has
-- three bots each deciding alone; this makes one plan and hands each bot its
-- part of it.
--
-- It composes, it does not decide: scoring lives in analysis/threat_score,
-- per-bot preference in analysis/target_matrix, concentration and hysteresis in
-- command/focus_fire, and who-does-what in command/roles. Keeping this a
-- composition is what makes each piece testable on its own and what stops this
-- file turning into the 1000-line god function every AI mod eventually grows.
--
-- Nothing here touches the engine. The output is advice, written to the
-- blackboard by the controller and read by the wrappers; a bot with no advice
-- behaves exactly like vanilla, which is the fallback for every failure path.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local Geo = ETAL.geometry
local Score = ETAL.threat_score
local Matrix = ETAL.target_matrix
local Focus = ETAL.focus_fire
local Roles = ETAL.roles

local C = {}

C.DEFAULT_TTL = 1.0

-- Cover bias: how strongly this bot should prefer being behind something over
-- having an angle. Anchored at health, nudged by role.
C.COVER_BIAS_BASE = 0.35
C.COVER_BIAS_HURT = 0.9   -- at zero health
C.COVER_BIAS_FLANKER = -0.2

local function cover_bias_for(bot, role, survival)
	local health = bot.health or 1
	if health < 0 then health = 0 elseif health > 1 then health = 1 end

	-- With the survival behaviour switched off a bot never escalates its
	-- cover-seeking as it gets hurt -- it stays at vanilla's own judgement.
	local bias = survival == false
		and C.COVER_BIAS_BASE
		or U.lerp(C.COVER_BIAS_HURT, C.COVER_BIAS_BASE, health)
	if role == Roles.FLANKER then
		bias = bias + C.COVER_BIAS_FLANKER
	end

	return U.clamp(bias, 0, 1)
end

-- world = { roster = { bots, players }, threats = { threats }, t }
-- Returns { advice = { [bot_key] = {...} }, focus = {...}, crew = {...} }
function C.plan(world, opts)
	opts = opts or {}

	local roster = world.roster or {}
	local bots = roster.bots or {}
	local players = roster.players or {}
	local threats = (world.threats and world.threats.threats) or {}
	local t = world.t or 0

	local crew = {
		focus_key = nil,
		bot_count = #bots,
		threat_count = #threats,
		t = t,
	}

	if #bots == 0 or #threats == 0 then
		return { advice = {}, focus = {}, crew = crew }
	end

	local context = {
		t = t,
		players = players,
		bots = bots,
		protect_radius = opts.protect_radius or 900,
		special_priority = opts.special_priority,
		suppression_awareness = opts.suppression_awareness,
	}

	local ranked = Score.rank(threats, context)
	local matrix = Matrix.build(ranked, bots)
	local crew_focus = Matrix.crew_focus(matrix, bots)
	crew.focus_key = crew_focus

	local focus = Focus.assign(matrix, bots, {
		concentration = opts.concentration or 0,
		cooldown = opts.cooldown or 0,
		crew_focus = crew_focus,
		previous = opts.previous,
		t = t,
	})

	local roles = Roles.assign(bots, ranked, {
		t = t,
		allow_flanking = opts.allow_flanking,
	})

	local by_key = {}
	for _, entry in ipairs(ranked) do by_key[entry.key] = entry end

	local ttl = opts.ttl or C.DEFAULT_TTL
	local advice = {}

	for _, bot in ipairs(bots) do
		local chosen = focus[bot.key]
		if chosen and not bot.downed then
			local role = roles[bot.key] or Roles.ANCHOR
			local entry = by_key[chosen.key]
			advice[bot.key] = {
				focus_key = chosen.key,
				focus_unit = entry and (entry.threat and entry.threat.unit or entry.unit) or nil,
				focus_is_special = entry and entry.is_special or false,
				focus_is_shield = entry and entry.is_shield or false,
				role = role,
				cover_bias = cover_bias_for(bot, role, opts.survival),
				until_t = t + ttl,
			}
		end
	end

	return { advice = advice, focus = focus, crew = crew }
end

if ETAL then ETAL.commander = C end

return C
