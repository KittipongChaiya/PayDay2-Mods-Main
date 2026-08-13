-- Auto Loot Bots :: the Crew Combat Brain (v5.8)
--
-- The manager half of first-party combat tactics: once per scan it elects the
-- crew's single focus target from the enemy snapshot the intel layer already
-- pays for, and publishes it -- as plain copies -- to the targeting hook and
-- the firing-position behaviour.
--
-- IT OWNS NOTHING ANOTHER MOD CLAIMED. Every gate below re-checks the registry
-- through serves(): from the scan ownership of a capability flips to an
-- external provider (registration itself takes a lifecycle tick to promote the
-- newcomer), the brain stops using that capability, with nothing to hand back.
-- The election itself runs for the UNION of its built-in consumers -- the
-- attention hook (target_selection) and the firing-position behaviour
-- (advanced_positioning) -- so losing one consumer never starves the other.
-- The brain has no lifecycle, no heartbeat and no suspension precisely because
-- it holds no state a failure could strand -- the entire record is one focus
-- table.
--
-- WHY NO ENGAGE TICK. Owning `engage` as the built-in changes nothing in the
-- bridge (bridge.lua stands down for BUILTIN_ID by design), so Phase 1 never
-- pauses logistics: bots fight exactly when vanilla decides they fight, only
-- better aimed and better placed. Suspension stays a consequence of external
-- delegation, which is what keeps a stock install's loot flow untouched.

local ALB = _G.AutoLootBots

ALB.combat_brain = ALB.combat_brain or (ALB.Manager and ALB.Manager.new("combat_brain"))
	or { name = "combat_brain", enabled = true }
local CB = ALB.combat_brain

CB._focus = CB._focus or nil -- { key, u_key, type, score, t, pos }
CB._now = CB._now or 0

function CB:master_enabled()
	return (ALB.settings and ALB.settings.combat_brain_enabled) and true or false
end

-- Does the registry confirm the built-in still serves `cap`? Fails CLOSED,
-- unlike the survival gate: survival keeps bots alive and must run through a
-- broken lookup; the brain's tactics are enhancements, and an enhancement that
-- cannot verify its mandate stays quiet. With no registry loaded at all there
-- is nobody to yield to, so the answer is yes.
function CB:_serves(cap)
	local RG = ALB.combat_ai
	if not (RG and RG.serves) then return true end
	local ok, serves = pcall(function() return RG:serves(cap) end)
	return (ok and serves) and true or false
end

-- Gate for the ATTENTION HOOK only: may the brain steer what bots aim at?
function CB:targeting_active()
	if not self:master_enabled() then return false end
	if not (ALB.settings and ALB.settings.targeting_focus_fire) then return false end
	return self:_serves("target_selection")
end

-- Gate for the ELECTION in tick(): does ANY built-in consumer still need a
-- focus? The hook wants one for aim (target_selection), the positioning
-- behaviour wants one for sightlines (advanced_positioning). Tying the
-- election to targeting alone silently killed firing positions whenever focus
-- fire was off or externally owned -- losing one capability must never take
-- down the implementation of another.
function CB:election_active()
	if not self:master_enabled() then return false end
	local S = ALB.settings
	if S and S.targeting_focus_fire and self:_serves("target_selection") then
		return true
	end
	if S and S.behavior_combat_position and self:_serves("advanced_positioning") then
		return true
	end
	return false
end

-- The published focus: a fresh table of plain values per call, no unit and no
-- raw engine key, per the same rule the public API follows.
function CB:focus()
	local f = self._focus
	if not f then return nil end
	return {
		key = f.key, type = f.type, score = f.score, t = f.t,
		pos = f.pos and _G.Vector3(f.pos.x, f.pos.y, f.pos.z) or nil,
	}
end

-- The raw engine key of the focus target, for the attention hook ONLY. Never
-- returned through focus(): a raw key raises when sorted or concatenated, so it
-- stays inside the brain/hook seam.
function CB:focus_u_key()
	return self._focus and self._focus.u_key or nil
end

-- Mean crew position -- the reference point "close to the crew" is measured
-- from. Guarded per bot: one unreadable position costs that bot its vote, not
-- the whole centre.
function CB:_crew_centre()
	if not (ALB.bots and ALB.bots.all_bots) then return nil end
	local ok, bots = pcall(ALB.bots.all_bots)
	if not ok or type(bots) ~= "table" or #bots == 0 then return nil end
	local x, y, z, n = 0, 0, 0, 0
	for i = 1, #bots do
		local okp, p = pcall(function() return bots[i]:position() end)
		if okp and p then x, y, z, n = x + p.x, y + p.y, z + p.z, n + 1 end
	end
	if n == 0 then return nil end
	return _G.Vector3(x / n, y / n, z / n)
end

-- Project the enemy snapshot into the plain rows targeting.elect consumes.
-- With no crew on the map (headless, or everyone in custody) distance is 0:
-- every enemy is "at" the crew and type alone decides.
function CB:_gather()
	local rows = {}
	if not (ALB.danger and ALB.danger.enemies) then return rows end
	local enemies = ALB.danger.enemies()
	local centre = self:_crew_centre()
	for i = 1, #enemies do
		local e = enemies[i]
		if e and e.key and e.pos then
			local dist = 0
			if centre then
				local okd, d = pcall(function() return mvector3.distance(centre, e.pos) end)
				if okd and type(d) == "number" then dist = d end
			end
			local u_key
			if e.unit then
				local okk, k = pcall(function() return e.unit:key() end)
				if okk then u_key = k end
			end
			rows[#rows + 1] = { key = e.key, type = e.type, dist = dist,
				u_key = u_key, pos = e.pos }
		end
	end
	return rows
end

function CB:tick(t)
	self._now = t or 0
	if not self:election_active() then
		self._focus = nil
		return
	end
	local rows = self:_gather()
	local key, score = ALB.targeting.elect(rows, {
		current = self._focus and self._focus.key or nil,
		hysteresis = (ALB.C and ALB.C.combat_focus_hysteresis) or 1.3,
		range = (ALB.settings and ALB.settings.combat_brain_range) or 3000,
	})
	if not key then
		self._focus = nil
		return
	end
	local previous = self._focus and self._focus.key or nil
	for i = 1, #rows do
		local row = rows[i]
		if row.key == key then
			-- A fresh record every election, with a COPIED position: aliasing the
			-- snapshot's vector would let the focus drift under the positioning
			-- behaviour between scans.
			self._focus = {
				key = row.key, u_key = row.u_key, type = row.type,
				score = score, t = self._now,
				pos = row.pos and _G.Vector3(row.pos.x, row.pos.y, row.pos.z) or nil,
			}
			if previous ~= key and ALB.logger then
				ALB.logger:debug(ALB.logger.SUB.combat, nil,
					"crew focus: %s%s", tostring(key),
					row.type and (" (" .. tostring(row.type) .. ")") or "")
			end
			return
		end
	end
	self._focus = nil
end

function CB:describe()
	if not self:master_enabled() then return "crew combat brain off" end
	local f = self._focus
	if not f then return "crew combat brain idle (no focus)" end
	return string.format("focused on %s%s", tostring(f.key),
		f.type and (" [" .. tostring(f.type) .. "]") or "")
end

function CB:on_start()
	self._focus = nil
	self._now = 0
end

function CB:on_stop()
	self._focus = nil
end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(CB)
end

return CB
