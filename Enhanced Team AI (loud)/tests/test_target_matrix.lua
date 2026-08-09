-- analysis/target_matrix.lua -- per-bot preferences over the ranked threats.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	mock.load("analysis/threat_score.lua")
	return mock.load("analysis/target_matrix.lua")
end

local function bot(key, x)
	return { key = key, pos = { x = x or 0, y = 0, z = 0 }, health = 1 }
end

local function threat(key, x, extra)
	local t = {
		key = key,
		pos = { x = x, y = 0, z = 0 },
		dis = math.abs(x),
		score = 100,
		verified = true,
		seen_by_keys = extra and extra.seen_by_keys or nil,
	}
	for k, v in pairs(extra or {}) do t[k] = v end
	return t
end

T.test("every bot gets a preference list", function()
	local M = fresh()
	local matrix = M.build({ threat("t1", 500) }, { bot("b1"), bot("b2", 100) })
	T.truthy(matrix["b1"])
	T.truthy(matrix["b2"])
end)

T.test("a bot prefers the threat nearer to itself when danger is equal", function()
	local M = fresh()
	local matrix = M.build({ threat("near", 200), threat("far", 3000) }, { bot("b1") })
	T.eq(matrix["b1"][1].key, "near")
end)

T.test("a much more dangerous threat outweighs a nearer one", function()
	local M = fresh()
	local matrix = M.build({
		threat("cop", 200, { score = 60 }),
		threat("dozer", 1200, { score = 190 }),
	}, { bot("b1") })
	T.eq(matrix["b1"][1].key, "dozer", "danger leads, distance only breaks the near ties")
end)

T.test("a bot that cannot see a threat ranks it below one it can", function()
	local M = fresh()
	local b = bot("b1")
	local matrix = M.build({
		threat("unseen", 200, { seen_by_keys = { other = true } }),
		threat("seen", 900, { seen_by_keys = { b1 = true } }),
	}, { b })
	T.eq(matrix["b1"][1].key, "seen", "ordering a bot onto something it cannot see is a wasted order")
end)

T.test("visibility is a penalty, not an exclusion", function()
	local M = fresh()
	local matrix = M.build({ threat("unseen", 200, { seen_by_keys = { other = true } }) }, { bot("b1") })
	T.eq(#matrix["b1"], 1, "it is still an option if it is the only one")
end)

T.test("preferences come back sorted, best first", function()
	local M = fresh()
	local m = M.build({
		threat("a", 200, { score = 50 }),
		threat("b", 200, { score = 150 }),
		threat("c", 200, { score = 100 }),
	}, { bot("b1") })
	T.eq(m["b1"][1].key, "b")
	T.eq(m["b1"][2].key, "c")
	T.eq(m["b1"][3].key, "a")
end)

T.test("equal preferences break on the threat key", function()
	local M = fresh()
	local m1 = M.build({ threat("aaa", 500), threat("bbb", 500) }, { bot("b1") })
	local m2 = M.build({ threat("bbb", 500), threat("aaa", 500) }, { bot("b1") })
	T.eq(m1["b1"][1].key, m2["b1"][1].key, "input order must not decide the outcome")
end)

T.test("an empty threat list yields an empty list per bot, not nil", function()
	local M = fresh()
	local m = M.build({}, { bot("b1") })
	T.eq(#m["b1"], 0)
end)

T.test("no bots yields an empty matrix", function()
	local M = fresh()
	T.eq(next(M.build({ threat("t1", 500) }, {})), nil)
end)

T.test("building the matrix does not mutate the threats", function()
	local M = fresh()
	local th = threat("t1", 500)
	M.build({ th }, { bot("b1"), bot("b2", 900) })
	T.eq(th.preference, nil)
end)

T.test("a downed bot is given no preferences", function()
	local M = fresh()
	local downed = bot("b1")
	downed.downed = true
	local m = M.build({ threat("t1", 500) }, { downed })
	T.eq(#m["b1"], 0, "a bot on the floor is not choosing targets")
end)

T.test("the matrix is a pure function of its inputs", function()
	local M = fresh()
	local threats, bots = { threat("a", 300), threat("b", 800) }, { bot("b1"), bot("b2", 400) }
	local function fingerprint()
		local m = M.build(threats, bots)
		local out = {}
		for _, key in ipairs({ "b1", "b2" }) do
			for _, entry in ipairs(m[key]) do
				out[#out + 1] = key .. ":" .. entry.key .. ":" .. string.format("%.6f", entry.preference)
			end
		end
		return table.concat(out, ",")
	end
	T.eq(fingerprint(), fingerprint())
end)
