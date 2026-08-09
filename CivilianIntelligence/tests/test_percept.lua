-- Civilian Intelligence :: perception
--
-- The engine boundary, and the module where the mod's central fairness claim is
-- either true or false. Everything a civilian believes enters here, and it may only
-- enter from four places:
--
--   * an alert vanilla's own listener delivered (already filtered by type, radius,
--     access and line of sight);
--   * a detection vanilla marked BOTH identified and verified;
--   * the corpse notice the attention system raises and vanilla discards;
--   * three global facts anyone in the building would have.
--
-- Nothing else. No scanning for players, no rays, no positions the civilian was not
-- handed. If this module is right, the mod cannot cheat; if it is wrong, no amount
-- of care downstream would matter.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("runtime/percept.lua")
local PC = CI.percept

local CFG = { gain_sight = 1.2, gain_gunfire = 0.9, gain_corpse = 1.5, gain_distress = 0.35 }

--============================================================================
-- alerts -- what a civilian heard
--============================================================================

T.test("violence heard is recorded as gunfire", function()
	for _, kind in ipairs({ "bullet", "explosion", "aggression", "fire" }) do
		local p = PC.from_alert(mock.alert(kind, { 1, 2, 3 }), CFG)
		T.neq(p, nil, kind .. " must be perceived")
		T.eq(p.field, "gunfire", kind .. " belongs in the gunfire channel")
		T.near(p.amount, CFG.gain_gunfire, 1e-9, kind .. " is worth the gunfire gain")
	end
end)

T.test("another civilian's panic is recorded as second-hand distress", function()
	local panicker = { _dead = false }
	local p = PC.from_alert(mock.alert("vo_distress", { 1, 2, 3 }, panicker), CFG)
	T.neq(p, nil, "a distress call must be perceived")
	T.eq(p.field, "distress", "it belongs in the social channel")
	T.near(p.amount, CFG.gain_distress, 1e-9, "and is worth the distress gain")
end)

T.test("vo_cbt is not a percept -- the civilian raises it against itself", function()
	-- CivilianLogicIdle._upd_detection synthesises {"vo_cbt", data.m_pos} and calls
	-- on_alert on the same civilian every detection pass (civilianlogicidle.lua:397).
	T.eq(PC.from_alert(mock.alert("vo_cbt", { 1, 2, 3 }), CFG), nil,
		"vo_cbt must carry no evidence at all")
end)

T.test("second-hand evidence with no first hand is refused", function()
	T.eq(PC.from_alert(mock.alert("vo_distress", { 1, 2, 3 }, nil), CFG), nil,
		"an unattributed distress call cannot be somebody else's panic")
end)

T.test("a civilian's own alert is never evidence to itself", function()
	local self_unit = { _dead = false }
	T.eq(PC.from_alert(mock.alert("bullet", { 1, 2, 3 }, self_unit), CFG, self_unit), nil,
		"an alert this civilian caused says nothing to it")
	T.neq(PC.from_alert(mock.alert("bullet", { 1, 2, 3 }, self_unit), CFG, { _dead = false }), nil,
		"but the same alert is real evidence to anyone else")
end)

T.test("a footstep is not evidence of a robbery", function()
	-- Vanilla propagates footsteps for stealth detection. Treating them as evidence
	-- would make every civilian in a building suspicious of anyone walking past.
	T.eq(PC.from_alert(mock.alert("footstep", { 1, 2, 3 }), CFG), nil, "a footstep says nothing")
end)

T.test("being shouted at is not evidence either", function()
	-- vo_intimidate is a player shouting. It is handled by the compliance lever; if
	-- it also fed confidence, intimidating a civilian would help convince them a
	-- robbery was underway, which is backwards.
	T.eq(PC.from_alert(mock.alert("vo_intimidate", { 1, 2, 3 }), CFG), nil, "a shout is not evidence")
end)

T.test("an unrecognised alert type is ignored rather than guessed at", function()
	T.eq(PC.from_alert(mock.alert("some_new_alert_type", { 1, 2 }), CFG), nil, "unknown types are ignored")
end)

T.test("a percept carries only the position the alert itself supplied", function()
	-- Engine positions are live mvectors mutated in place; holding the reference
	-- would make a remembered position track the criminal around the map.
	local pos = { 7, 8, 9 }
	local p = PC.from_alert(mock.alert("bullet", pos), CFG)
	T.neq(p.pos, pos, "the percept must not alias the engine's vector")
	T.eq(p.pos[1], 7, "but must carry the same value")
	pos[1] = 999
	T.eq(p.pos[1], 7, "and must not follow it when the engine moves it")
	T.eq(PC.from_alert(mock.alert("bullet", nil), CFG).pos, nil,
		"an alert with no epicentre yields no position -- one is never invented")
end)

T.test("a malformed alert is survivable", function()
	for _, bad in ipairs({ {}, { 12 }, { {} } }) do
		local ok = pcall(function() PC.from_alert(bad, CFG) end)
		T.truthy(ok, "a malformed alert must not raise inside a hook body")
	end
	T.eq(PC.from_alert(nil, CFG), nil, "nothing at all yields nothing")
	T.eq(PC.from_alert(mock.alert("bullet", { 1 }), nil), nil, "and so does a missing config")
end)

--============================================================================
-- sight -- what a civilian actually saw
--============================================================================

T.test("a verified sighting of something frightening is first-hand evidence", function()
	local p = PC.from_attention(mock.attention({ reaction = 6 }), CFG)
	T.neq(p, nil, "the sighting registers")
	T.eq(p.field, "sight", "as first-hand evidence")
	T.near(p.amount, CFG.gain_sight, 1e-9, "worth the sight gain")
end)

T.test("an UNVERIFIED detection is not knowledge", function()
	-- This is the heart of the fairness claim. Vanilla marks a detection verified
	-- only once it has actually confirmed line of sight. Acting on an unverified one
	-- would be a civilian reacting to someone they have not yet seen.
	T.eq(PC.from_attention(mock.attention({ verified = false }), CFG), nil,
		"an unverified detection must never become a memory")
	T.eq(PC.from_attention(mock.attention({ identified = false }), CFG), nil,
		"and neither must an unidentified one")
end)

T.test("something the civilian is not frightened of is not evidence", function()
	T.eq(PC.from_attention(mock.attention({ reaction = 1 }), CFG), nil,
		"an idle reaction is just another person in the room")
	T.neq(PC.from_attention(mock.attention({ reaction = 10 }), CFG), nil,
		"a stronger reaction than scared still counts")
end)

T.test("a sighting carries the position vanilla already computed", function()
	local pos = { 4, 5, 6 }
	local p = PC.from_attention(mock.attention({ pos = pos }), CFG)
	T.neq(p.pos, pos, "the percept must not alias the attention handler's vector")
	T.eq(p.pos[2], 5, "but must carry the same value")
	pos[2] = 999
	T.eq(p.pos[2], 5, "and must not follow the detected unit")
end)

T.test("the scared threshold is read from the engine, not hardcoded", function()
	local saved = _G.AIAttentionObject
	_G.AIAttentionObject = { REACT_SCARED = 99 }
	T.eq(PC.from_attention(mock.attention({ reaction = 6 }), CFG), nil,
		"a build that renumbers the reactions is followed, not overridden")
	_G.AIAttentionObject = nil
	T.neq(PC.from_attention(mock.attention({ reaction = 6 }), CFG), nil,
		"and its absence falls back to the documented value")
	_G.AIAttentionObject = saved
end)

T.test("a malformed attention object is survivable", function()
	for _, bad in ipairs({ {}, { verified = true } }) do
		local ok = pcall(function() PC.from_attention(bad, CFG) end)
		T.truthy(ok, "a malformed detection must not raise")
	end
	T.eq(PC.from_attention(nil, CFG), nil, "nothing at all yields nothing")
end)

--============================================================================
-- the world -- global facts, never positions
--============================================================================

T.test("the three global facts are read from the group AI state", function()
	local w = PC.world(mock.group_ai_state({ police_called = true, weapons_hot = true, whisper = false }))
	T.truthy(w.alarm, "the alarm state is read")
	T.truthy(w.weapons_hot, "and whether weapons are hot")
	T.falsy(w.whisper, "and whether the heist is still quiet")
end)

T.test("a state that does not answer yields false, never nil", function()
	-- Consumers read these directly; a nil would be indistinguishable from false and
	-- would silently change which branch the appraisal took.
	local w = PC.world({})
	T.eq(w.alarm, false, "alarm defaults to false")
	T.eq(w.weapons_hot, false, "weapons_hot defaults to false")
	T.eq(w.whisper, false, "whisper defaults to false")
end)

T.test("no game at all yields a complete, quiet world", function()
	for _, bad in ipairs({ 12, "state" }) do
		local w = PC.world(bad)
		T.eq(w.alarm, false, "a " .. type(bad) .. " yields a quiet world")
	end
	local w = PC.world(nil)
	T.eq(w.alarm, false, "and so does nothing at all")
	T.eq(w.weapons_hot, false, "in every field")
end)

T.test("a state whose accessors throw is survivable", function()
	local hostile = {}
	function hostile:is_police_called() error("engine said no") end
	local ok, w = pcall(function() return PC.world(hostile) end)
	T.truthy(ok, "a throwing accessor must not propagate")
	T.eq(w.alarm, false, "and the fact degrades to false")
end)

--============================================================================
-- eligibility -- civilians the mod must not touch
--============================================================================

T.test("an ordinary civilian is eligible", function()
	T.truthy(PC.eligible(mock.logic_data()), "the common case")
end)

T.test("a civilian a mission script owns is left completely alone", function()
	-- Safehouse NPCs and scripted props carry ignores_aggression. Reasoning about
	-- them at all risks changing behaviour a mission depends on exactly.
	T.falsy(PC.eligible(mock.logic_data({ char_tweak = { ignores_aggression = true } })),
		"ignores_aggression means hands off")
end)

T.test("a civilian with no character tweak is left alone", function()
	T.falsy(PC.eligible(mock.logic_data({ char_tweak = false })), "an unrecognisable civilian is skipped")
end)

T.test("a civilian that has left the world is not eligible", function()
	T.falsy(PC.eligible(mock.logic_data({ unit = { _dead = true } })), "a dead civilian is skipped")
	T.falsy(PC.eligible(mock.logic_data({ unit = false })), "and so is one with no unit")
end)

T.test("nonsense is not eligible and does not raise", function()
	for _, bad in ipairs({ {}, 12, "data" }) do
		local ok, result = pcall(function() return PC.eligible(bad) end)
		T.truthy(ok, "eligibility must never raise")
		T.falsy(result, "and nonsense is never eligible")
	end
	T.falsy(PC.eligible(nil), "nor is nothing at all")
end)
