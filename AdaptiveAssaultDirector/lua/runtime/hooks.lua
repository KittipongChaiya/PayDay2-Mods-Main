-- Adaptive Assault Director :: the engine boundary. Five chaining hooks on
-- GroupAIStateBesiege at the moments vanilla commits each pacing number
-- (see the plan's verified-facts table). Writes are limited to:
--   task_data.assault.force            (at _begin_assault_task)
--   task_data.assault.phase_end_t      (once, at sustain entry)
--   task_data.assault.next_dispatch_t  (at _end_regroup_task, delay part only)
--   self._tweak_data.assault.force_pool (clone-on-write, always restored)
--
-- The force_pool tweak write exists because vanilla recomputes the pool as a
-- local every _upd_assault_task (:479) -- there is no stored field to scale.
-- The table is SHARED tweak data, so restore is mandatory at assault end, on
-- disable, and on uninstall.

local AAD = _G.AdaptiveAssaultDirector
local HK = {}
AAD.hooks = HK

HK._installed = false
HK._pool_saved = nil
HK._sustain_scaled = false
HK._dispatch_was_nil = false

local function mults()
	return AAD.controller.multipliers()
end

local function scale_pool(besiege, mult)
	if HK._pool_saved or mult == 1 then
		return
	end

	local tweak = besiege._tweak_data and besiege._tweak_data.assault
	local pool = tweak and tweak.force_pool

	if type(pool) ~= "table" then
		return
	end

	local original = {}

	for i, v in ipairs(pool) do
		original[i] = v
		pool[i] = v * mult
	end

	HK._pool_saved = { table = pool, values = original }
end

function HK.restore_tweaks()
	local saved = HK._pool_saved

	if not saved then
		return
	end

	for i, v in ipairs(saved.values) do
		saved.table[i] = v
	end

	HK._pool_saved = nil
end

function HK.install(env)
	if HK._installed then
		return
	end

	local Hooks = env.Hooks
	local Besiege = env.GroupAIStateBesiege

	if not (Hooks and Besiege) then
		return
	end

	HK._installed = true

	Hooks:PostHook(Besiege, "update", "aad_tick", function(self, t, dt)
		AAD.controller.tick(t, dt)
	end)

	Hooks:PostHook(Besiege, "_begin_assault_task", "aad_begin_assault", function(self)
		AAD.controller.notify_assault_begin()
		HK._sustain_scaled = false
		HK.restore_tweaks()

		local m = mults()
		local task = self._task_data and self._task_data.assault

		if task and type(task.force) == "number" and m.force ~= 1 then
			local before = task.force
			task.force = math.ceil(task.force * m.force)
			AAD.log.debug("assault force " .. before .. " -> " .. task.force .. " (x" .. m.force .. ")")
		end

		scale_pool(self, m.force_pool)

		-- One line per assault at info level, so a normal session leaves a
		-- readable trail without the player having to turn anything on. Only
		-- while actually adapting: for a client this would otherwise repeat
		-- forever, and install already reported that case once.
		local d = AAD.controller.diagnostics()

		if d.active then
			AAD.log.info(string.format(
				"assault: tension %.2f (%s) -> force x%.2f  pool x%.2f  sustain x%.2f  break x%.2f",
				d.score or 0, tostring(d.zone), m.force, m.force_pool, m.sustain, m.break_len))
		end
	end)

	Hooks:PostHook(Besiege, "_upd_assault_task", "aad_upd_assault", function(self)
		local task = self._task_data and self._task_data.assault

		if not task or task.phase ~= "sustain" or HK._sustain_scaled then
			return
		end

		HK._sustain_scaled = true

		local m = mults()

		if m.sustain ~= 1 and type(task.phase_end_t) == "number" then
			local t = self._t
			local before = task.phase_end_t
			task.phase_end_t = t + (task.phase_end_t - t) * m.sustain
			AAD.log.debug("sustain end " .. before .. " -> " .. task.phase_end_t .. " (x" .. m.sustain .. ")")
		end
	end)

	Hooks:PreHook(Besiege, "_end_regroup_task", "aad_pre_end_regroup", function(self)
		local task = self._task_data and self._task_data.assault
		HK._dispatch_was_nil = task ~= nil and task.next_dispatch_t == nil
	end)

	Hooks:PostHook(Besiege, "_end_regroup_task", "aad_end_regroup", function(self)
		HK.restore_tweaks()

		local task = self._task_data and self._task_data.assault

		if not (HK._dispatch_was_nil and task and type(task.next_dispatch_t) == "number") then
			return
		end

		local m = mults()

		if m.break_len ~= 1 then
			local t = self._t
			local before = task.next_dispatch_t
			task.next_dispatch_t = t + (task.next_dispatch_t - t) * m.break_len
			AAD.log.debug("next assault " .. before .. " -> " .. task.next_dispatch_t .. " (x" .. m.break_len .. ")")
		end
	end)
end

function HK.uninstall(env)
	if not HK._installed then
		return
	end

	HK.restore_tweaks()

	local Hooks = env.Hooks
	Hooks:RemovePostHook("aad_tick")
	Hooks:RemovePostHook("aad_begin_assault")
	Hooks:RemovePostHook("aad_upd_assault")
	Hooks:RemovePreHook("aad_pre_end_regroup")
	Hooks:RemovePostHook("aad_end_regroup")

	HK._installed = false
end
