-- Auto Loot Bots :: in-game self-test (v3)
--
-- A runtime invariant check, complementary to the offline headless suite. Run it
-- from the options menu (or console: AutoLootBots:self_test()) to confirm the mod
-- is internally consistent in the current session. It only reads state and logs a
-- PASS/FAIL line per check; it never changes anything. Returns true iff all pass.

local ALB = _G.AutoLootBots

local EXPECTED_MANAGERS = {
	"mission_analysis", "navigation", "reservation", "task_scheduler",
	"behavior", "delivery", "stats", "coordinator", "threat", "drills", "ecm",
	"watchdog", "world_model", "influence", "visibility", "intent", "mission_plan", "arbiter", "teamwork", "interaction", "recovery",
	-- v5.7: the combat-delegation managers. Registered even with no combat-AI mod
	-- installed -- with nothing registered they resolve ownership to the built-in
	-- provider and do nothing else, which is what a stock install should look like.
	"combat_ai", "combat_bridge",
}

-- v4 core spine modules that must be present for the coordinator/module layer.
local EXPECTED_V4_CORE = { "blackboard", "capabilities", "sync", "tasks" }

-- v5 core: the seeded generator every humanisation decision draws from.
local EXPECTED_V5_CORE = { "rng" }

-- v5.7 core: suspension, the public API, and the danger authority every other
-- layer now asks instead of reading a map for itself.
local EXPECTED_V57_CORE = { "suspension", "api", "danger", "placement", "survival" }

local function check(name, ok, detail, results)
	results[#results + 1] = { name = name, ok = ok and true or false, detail = detail }
	local tag = ok and "PASS" or "FAIL"
	ALB.logger:info(ALB.logger.SUB.watchdog, nil, "self-test %s :: %s%s",
		tag, name, detail and ("  (" .. detail .. ")") or "")
	return ok and true or false
end

-- All expected managers are registered.
local function check_managers(results)
	local missing = {}
	for _, n in ipairs(EXPECTED_MANAGERS) do
		if not (ALB.registry and ALB.registry:get(n)) then missing[#missing + 1] = n end
	end
	return check("managers registered", #missing == 0, #missing > 0 and ("missing: " .. table.concat(missing, ",")) or nil, results)
end

-- The event bus delivers a round-trip.
local function check_events(results)
	local got = false
	ALB.events:subscribe("alb_selftest_ping", "selftest", function() got = true end)
	ALB.events:emit("alb_selftest_ping", {})
	ALB.events:unsubscribe("alb_selftest_ping", "selftest")
	return check("event bus round-trip", got, nil, results)
end

-- State invariants. These are defined once in logging/invariants.lua and shared
-- with the watchdog, so the on-demand self-test and the continuous monitor can
-- never disagree about what a consistent state looks like.
local function check_invariants(results)
	local INV = ALB.log_invariants
	if not INV then
		return check("state invariants", false, "logging/invariants.lua not loaded", results)
	end
	local all = INV.check_all()
	local ok = true
	for _, entry in ipairs(INV.ALL) do
		local problems = all[entry.name] or {}
		local passed = check(entry.name .. " consistency", #problems == 0, problems[1], results)
		ok = passed and ok
	end
	return ok
end

-- The v4 core spine is loaded (blackboard, capabilities, sync, tasks).
local function check_v4_core(results)
	local missing = {}
	for _, n in ipairs(EXPECTED_V4_CORE) do
		if ALB[n] == nil then missing[#missing + 1] = n end
	end
	return check("v4 core present", #missing == 0,
		#missing > 0 and ("missing: " .. table.concat(missing, ",")) or nil, results)
end

-- The v5 core is loaded, and -- once a heist is actually running -- the generator
-- has been seeded for it. An unseeded RNG still returns valid numbers, so this
-- would never surface as a crash; what it would cost is reproducibility, which is
-- the whole reason the mod owns a generator at all. Outside a heist being
-- unseeded is the correct state, so the seed is only asserted while the
-- controller is active.
local function check_v5_core(results)
	local missing = {}
	for _, n in ipairs(EXPECTED_V5_CORE) do
		if ALB[n] == nil then missing[#missing + 1] = n end
	end
	if #missing > 0 then
		return check("v5 core present", false, "missing: " .. table.concat(missing, ","), results)
	end
	local in_heist = ALB.controller and ALB.controller._active
	local ok = (not in_heist) or ALB.rng.seeded
	return check("v5 core present", ok,
		(not ok) and "rng was never seeded for this heist" or nil, results)
end

-- The v5.7 core is loaded, and survival is genuinely still ours.
--
-- The second half is the check worth having. With no combat-AI mod installed,
-- `retreat` and `regroup` must be owned by the built-in provider -- if they are
-- not, something has claimed them and bots have quietly stopped getting out of
-- the open, which is invisible until somebody dies in a doorway.
local function check_v57_core(results)
	local missing = {}
	for _, n in ipairs(EXPECTED_V57_CORE) do
		if ALB[n] == nil then missing[#missing + 1] = n end
	end
	if #missing > 0 then
		return check("v5.7 core present", false,
			"missing: " .. table.concat(missing, ","), results)
	end
	if not (ALB.combat_ai and ALB.combat_ai.external_active) then
		return check("v5.7 core present", true, nil, results)
	end
	local external, owner = ALB.combat_ai:external_active()
	if not external then
		local unowned = {}
		for _, cap in ipairs({ "retreat", "regroup" }) do
			if not ALB.combat_ai:serves(cap) then unowned[#unowned + 1] = cap end
		end
		return check("v5.7 core present", #unowned == 0,
			#unowned > 0 and ("survival not served: " .. table.concat(unowned, ",")) or nil,
			results)
	end
	return check("v5.7 core present", true,
		"combat delegated to " .. tostring(owner), results)
end

-- The v4.1 diagnostics layer is loaded and coherent.
local function check_diagnostics(results)
	local missing = {}
	for _, n in ipairs({ "logger", "log_format", "log_sinks", "log_context",
		"log_tap", "log_invariants", "watchdog" }) do
		if ALB[n] == nil then missing[#missing + 1] = n end
	end
	return check("diagnostics layer present", #missing == 0,
		#missing > 0 and ("missing: " .. table.concat(missing, ",")) or nil, results)
end

-- The assignment solver returns a sane result on a tiny known problem.
local function check_solver(results)
	local ok = false
	if ALB.solver then
		local out = ALB.solver.min_cost_assign({ { -5, -1 }, { -1, -5 } }, 2, 2)
		ok = (#out == 2)
	end
	return check("solver sanity", ok, nil, results)
end

function ALB:self_test()
	local results = {}
	local all = true
	all = check_managers(results) and all
	all = check_events(results) and all
	all = check_invariants(results) and all
	all = check_v4_core(results) and all
	all = check_v5_core(results) and all
	all = check_v57_core(results) and all
	all = check_diagnostics(results) and all
	all = check_solver(results) and all
	ALB.logger:info(ALB.logger.SUB.watchdog, nil, "self-test %s (%d checks)",
		all and "ALL PASS" or "FAILURES PRESENT", #results)
	return all, results
end
