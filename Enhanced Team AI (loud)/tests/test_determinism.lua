-- Determinism: the same situation must always produce the same orders.
--
-- Lua hash iteration order is not stable, and the engine keys everything by unit
-- key. Without a deliberate ordering discipline the crew's plan would differ run
-- to run for identical input, which makes a bug report unreproducible and makes
-- two machines disagree about what the bots are doing.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine({ groupai = { whisper_mode = false, enemy_weapons_hot = true } })
	local ns = mock.fresh()
	for _, m in ipairs({
		"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
		"core/profiles.lua", "core/budget.lua", "core/blackboard.lua",
		"world/geometry.lua", "analysis/threat_score.lua", "analysis/target_matrix.lua",
		"command/focus_fire.lua", "command/roles.lua", "command/commander.lua",
	}) do mock.load(m) end
	return ns.commander, ns
end

local function bot(name, x, health)
	return { key = mock.opaque_key(name), pos = { x = x, y = 0, z = 0 }, health = health or 1 }
end

local function threat(name, x, special)
	return {
		key = mock.opaque_key(name), pos = { x = x, y = 0, z = 0 }, dis = math.abs(x),
		verified = true, is_special = special or false, is_shield = false, seen_by = 1,
	}
end

-- A deliberately ambiguous board: several equidistant threats, several
-- interchangeable bots. Anything order-dependent shows up here.
local function board()
	return {
		bots = { bot("bot1", 0), bot("bot2", 0), bot("bot3", 0) },
		threats = {
			threat("copA", 500), threat("copB", 500), threat("copC", 500),
			threat("copD", 500), threat("dozer", 500, true),
		},
	}
end

local function permute(list, seed)
	local out = {}
	for i, v in ipairs(list) do out[i] = v end
	-- Deterministic shuffle so a failure is reproducible.
	local state = seed
	for i = #out, 2, -1 do
		state = (state * 16807) % 2147483647
		local j = state % i + 1
		out[i], out[j] = out[j], out[i]
	end
	return out
end

local function fingerprint(C, bots, threats, opts)
	local plan = C.plan({
		roster = { bots = bots, players = {} },
		threats = { threats = threats },
		t = 100,
	}, opts or { concentration = 0.6, allow_flanking = true })

	local parts = {}
	for _, b in ipairs({ "bot1", "bot2", "bot3" }) do
		for _, record in ipairs(bots) do
			if tostring(record.key) == "key:" .. b then
				local a = plan.advice[record.key]
				parts[#parts + 1] = b .. "=" .. (a and (tostring(a.focus_key) .. "/" .. a.role) or "-")
			end
		end
	end
	parts[#parts + 1] = "crew=" .. tostring(plan.crew.focus_key)
	return table.concat(parts, ",")
end

T.test("an identical board plans identically across repeated runs", function()
	local C = fresh()
	local b = board()
	local first = fingerprint(C, b.bots, b.threats)
	for _ = 1, 50 do
		T.eq(fingerprint(C, b.bots, b.threats), first)
	end
end)

T.test("shuffling the input order does not change the plan", function()
	local C = fresh()
	local b = board()
	local first = fingerprint(C, b.bots, b.threats)
	for seed = 1, 40 do
		local shuffled_bots = permute(b.bots, seed)
		local shuffled_threats = permute(b.threats, seed * 7 + 1)
		T.eq(fingerprint(C, shuffled_bots, shuffled_threats), first,
			"input order decided the outcome with seed " .. seed)
	end
end)

T.test("the ranking of equal-scoring threats is stable", function()
	local C, ns = fresh()
	local threats = {}
	for i = 1, 12 do threats[i] = threat(string.format("cop%02d", i), 500) end
	local function order(list)
		local ranked = ns.threat_score.rank(list, { t = 100 })
		local names = {}
		for i, r in ipairs(ranked) do names[i] = tostring(r.key) end
		return table.concat(names, ",")
	end
	local first = order(threats)
	for seed = 1, 20 do
		T.eq(order(permute(threats, seed)), first)
	end
end)

T.test("iterating engine-keyed tables never compares the keys directly", function()
	-- unit:key() is userdata: `<` on it raises. The mock's opaque keys reproduce
	-- that, so a module that sorted raw keys would already have failed above --
	-- this asserts the trap is real, so the guarantee is not vacuous.
	local a, b = mock.opaque_key("a"), mock.opaque_key("b")
	T.raises(function() return a < b end, "the opaque key stand-in is not actually hostile")
end)

