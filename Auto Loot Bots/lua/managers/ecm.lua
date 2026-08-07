-- Auto Loot Bots :: ECM management (v4, experimental)
--
-- Keeps stealth ECM coverage continuous by having a free bot place a jammer when
-- coverage is absent or about to lapse, chaining them without wasteful overlap
-- (the policy lives in the pure ALB.ecm core). Registered as the "ecm_deploy"
-- coordinator task type, stealth-only.
--
-- EXPERIMENTAL and OFF by default: spawning a real deployable and assigning it a
-- peer owner is the riskiest multiplayer surface (bots have no peer id, so the
-- host peer is borrowed), so the whole module is capability-gated (self-disables
-- without ECMJammerBase.spawn), host-only, fully guarded, and must be validated
-- in-game before use. The scheduling logic is unit-tested; the spawn is not.

local ALB = _G.AutoLootBots

ALB.ecm_manager = ALB.ecm_manager or (ALB.Manager and ALB.Manager.new("ecm")) or { name = "ecm", enabled = true }
local M = ALB.ecm_manager

M._placed = M._placed or {}   -- list of { expiry = t }

-- Record a freshly placed jammer's expiry time.
function M:record(expiry)
	self._placed[#self._placed + 1] = { expiry = expiry }
end

-- Active expiry times at `now`, pruning lapsed jammers in place.
function M:expiries(now)
	local out, kept = {}, {}
	for i = 1, #self._placed do
		local rec = self._placed[i]
		if rec.expiry > now then
			out[#out + 1] = rec.expiry
			kept[#kept + 1] = rec
		end
	end
	self._placed = kept
	return out
end

function M:_opts()
	local C = ALB.C or {}
	return { max_active = C.ecm_max_active or 2, lead = C.ecm_renew_lead or 5 }
end

-- Stealth (whisper mode) is the only phase ECM chaining matters; guarded.
function M:_stealth()
	local ok, res = pcall(function()
		local m = rawget(_G, "managers")
		local gs = m and m.groupai and m.groupai.state and m.groupai:state()
		if gs and gs.whisper_mode then return gs:whisper_mode() and true or false end
		return false
	end)
	return ok and res or false
end

-- The host player's peer id, borrowed as the deployable owner (bots have none).
function M:_host_peer_id()
	local ok, id = pcall(function()
		local m = rawget(_G, "managers")
		local s = m and m.network and m.network:session()
		local lp = s and s.local_peer and s:local_peer()
		return lp and lp.id and lp:id()
	end)
	if ok and id then return id end
	return 1
end

-- Spawn a jammer at the bot's position and record its expiry. Host-only, feature-
-- detected, fully guarded; the engine's ECMJammerBase.spawn network-syncs it.
function M:place(bot, now)
	if not (ALB.sync and ALB.sync.is_host and ALB.sync.is_host()) then return false end
	local ECMClass = rawget(_G, "ECMJammerBase")
	if not ECMClass or type(ECMClass.spawn) ~= "function" then return false end
	local ok = pcall(function()
		local pos = bot:position()
		local rot = (bot.rotation and bot:rotation()) or nil
		ECMClass.spawn(pos, rot, 0, bot, self:_host_peer_id())
	end)
	if ok then
		self:record((now or 0) + ((ALB.C and ALB.C.ecm_duration) or 20))
		ALB.logger:info(ALB.logger.SUB.ecm, nil, "placed a jammer (chaining coverage)")
	end
	return ok
end

--== task type ===============================================================

-- Migrated off the coordinator's task registry onto the v5 interaction driver as
-- an IN-PLACE interaction: the bot deploys where it stands, so there is no travel
-- phase at all. It still gains the driver's reservation (one placement at a
-- time, through the shared `ecm_slot` claim), failover, cooldown and telemetry.
local ECM_DEF = {
	id = "ecm_deploy",
	in_place = true,
	enabled = function()
		if not (ALB.settings and ALB.settings.ecm_management) then return false end
		return (ALB.capabilities and ALB.capabilities:supported("ecm_control")) and true or false
	end,
	discover = function(ctx)
		if not M:_stealth() then return {} end
		local now = (ctx and ctx.t) or 0
		if not ALB.ecm.should_place(M:expiries(now), now, M:_opts()) then return {} end
		-- One placement at a time: a singleton target the driver claims.
		return { { key = "ecm_slot" } }
	end,
	-- The slot is a concept, not an object: it exists whenever coverage is wanted,
	-- and `still_needed` is the real question.
	exists = function() return true end,
	still_needed = function(_target, now)
		return ALB.ecm.should_place(M:expiries(now or 0), now or 0, M:_opts()) and true or false
	end,
	can_interact = function(_bot, _target) return true end,
	begin = function(bot, _target, _inst, now) return M:place(bot, now or 0) end,
	interaction_done = function() return true end,
	cfg = { interact_timeout = 5, verify_timeout = 2 },
}

if ALB.capabilities then
	ALB.capabilities:register("ecm_control", function()
		local C = rawget(_G, "ECMJammerBase")
		return (C and type(C.spawn) == "function") and true or false
	end)
end
if ALB.interaction then ALB.interaction:register_definition(ECM_DEF) end

function M:on_start() self._placed = {} end
function M:on_stop() self._placed = {} end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(M)
end

return M
