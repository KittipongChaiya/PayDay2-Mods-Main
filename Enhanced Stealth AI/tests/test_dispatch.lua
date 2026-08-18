-- Dispatch: descriptor shape against the source-proven vanilla form, E6 post
-- protection, and SO id namespacing.
--
-- Reference shapes:
--   ElementSpecialObjective:on_executed   elementspecialobjective.lua:353-367
--   ElementSpecialObjective:get_objective elementspecialobjective.lua:406-433
--   AI search objective                   elementspecialobjective.lua:482-484

return function(T, M, ESAI)
	local Dispatch = ESAI.Dispatch
	local Board = ESAI.Board
	local Config = ESAI.Config
	local Profiles = ESAI.Profiles

	Config:set("profile", "tactical")

	local profile = Config:profile()

	Board:arm()

	local record = Board:file("lost_contact", 11, 22, 33, 77, "guard_a", 0)

	T.ok(record ~= nil, "record filed for dispatch tests")

	-- --- objective shape -----------------------------------------------------

	local area = {
		nav_segs = {
			[77] = true
		}
	}
	local objective = Dispatch.build_objective(record, profile, Vector3, area)

	T.eq(objective.type, "defend_area", "objective type is vanilla's own search type")
	T.eq(objective.nav_seg, 77, "nav_seg carried from the record")
	T.eq(objective.stance, "ntl", "stance is ntl so investigating never blows stealth")
	T.eq(objective.pose, "stand", "pose is a valid _POSES value")
	T.eq(objective.haste, "walk", "guard walks; never sprints to the evidence")
	T.eq(objective.attitude, "avoid", "attitude is a valid _ATTITUDES value")
	T.eq(objective.scan, true, "guard scans on arrival")
	T.eq(objective.forced, false, "objective is never forced")
	T.eq(objective.interrupt_dis, Profiles.SHARED.interrupt_dis, "interrupt distance set")
	T.eq(objective.esai_id, record.id, "identity marker present for safe release")
	T.eq(objective.pos.x, 11, "objective aims at the frozen evidence position")
	T.eq(objective.pos.y, 22, "…y")
	T.eq(objective.pos.z, 33, "…z")
	T.ok(objective.area == area, "area attached")

	-- --- descriptor shape ----------------------------------------------------

	local desc = Dispatch.build_descriptor(record, profile, Vector3, objective, function()
		return true
	end, function()
		return
	end)

	T.ok(desc.objective == objective, "descriptor carries the objective")
	T.eq(desc.AI_group, "enemies", "AI_group is a valid _AI_GROUPS value")
	T.eq(desc.usage_amount, 1, "one-shot: usage_amount is 1")
	T.eq(desc.repeatable, false, "never repeatable")
	T.eq(desc.base_chance, 1, "administered on the first eligible poll")
	T.eq(desc.chance_inc, 0, "no chance ramp")
	T.eq(desc.search_dis_sq, profile.dispatch_radius * profile.dispatch_radius, "search radius squared")
	T.eq(desc.search_pos.x, 11, "search position is the evidence position")
	T.ok(desc.access == nil, "access omitted so add_special_objective derives it from AI_group")
	T.ok(type(desc.verification_clbk) == "function", "verification callback present")
	T.ok(type(desc.admin_clbk) == "function", "administration callback present")

	-- --- E6: post protection (pure) -----------------------------------------

	local protected = {
		"security",
		"guard",
		"act",
		"phalanx",
		"sniper",
		"follow",
		"surrender",
		"revive",
		"hunt",
		"defend_area"
	}

	for _, otype in ipairs(protected) do
		T.ok(Dispatch.objective_blocks_reassignment(otype, false), otype .. " guards are never pulled")
	end

	T.ok(not Dispatch.objective_blocks_reassignment("free", false), "free guards may be pulled")
	T.ok(not Dispatch.objective_blocks_reassignment(nil, false), "guards with no objective may be pulled")
	T.ok(Dispatch.objective_blocks_reassignment("free", true), "a forced objective is never overridden")

	-- --- E6: verify_candidate against live-ish units -------------------------

	local function fake_unit(opts)
		opts = opts or {}

		local u = {}

		function u:key()
			return "u"
		end

		function u:movement()
			return {
				cool = function()
					return opts.cool ~= false
				end
			}
		end

		function u:character_damage()
			return {
				dead = function()
					return opts.dead == true
				end
			}
		end

		function u:brain()
			return {
				objective = function()
					return opts.objective
				end,
				surrendered = function()
					return opts.surrendered == true
				end,
				converted = function()
					return opts.converted == true
				end
			}
		end

		return u
	end

	T.ok(Dispatch.verify_candidate(fake_unit({})), "a free, cool, healthy guard is eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ cool = false })), "an alarmed guard is not eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ dead = true })), "a dead guard is not eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ surrendered = true })), "a surrendered guard is not eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ converted = true })), "a converted guard is not eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ objective = { type = "security" } })), "a guard on a scripted security post is not eligible")
	T.ok(not Dispatch.verify_candidate(fake_unit({ objective = { type = "free", forced = true } })), "a forced objective is not eligible")
	T.ok(Dispatch.verify_candidate(fake_unit({ objective = { type = "free" } })), "a roaming guard is eligible")
	T.ok(not Dispatch.verify_candidate(nil), "nil unit is not eligible")

	-- --- id namespacing ------------------------------------------------------

	local a = Dispatch:_next_so_id()
	local b = Dispatch:_next_so_id()

	T.ok(a:sub(1, 5) == "ESAI_", "SO ids are namespaced")
	T.ok(a ~= b, "SO ids are unique")

	-- --- end-to-end through the mocked group AI ------------------------------

	Board:arm()

	local live = Board:file("lost_contact", 5, 6, 7, 88, "guard_b", 0)

	M.time = 100

	local dispatched = Dispatch:try_dispatch(live, 100)

	T.ok(dispatched, "dispatch reaches add_special_objective")
	T.eq(live.state, Board.STATE_DISPATCHED, "record marked dispatched")

	local registered_id, registered = next(M.special_objectives)

	T.ok(registered ~= nil, "special objective registered with the group AI")
	T.eq(registered.objective.nav_seg, 88, "registered objective targets the right segment")

	-- Administration hands the objective to a guard.
	local guard = M.unit("guard_b")

	registered.admin_clbk(guard)

	T.eq(live.assigned_key, "guard_b", "assignment recorded")
	T.ok(M.special_objectives[registered_id] == nil, "special objective removed once taken")

	-- Dwell expiry releases the guard.
	guard._objective = {
		esai_id = live.id
	}
	Dispatch._inflight[live.id] = {
		so_id = registered_id,
		unit = guard
	}

	Dispatch:_release(live)

	T.eq(live.state, Board.STATE_SPENT, "record spent after the guard has looked")
	T.ok(guard._objective == nil, "guard released back to the group AI")

	-- Release must not touch a guard that something else reassigned.
	local other = M.unit("guard_c")

	other._objective = {
		type = "security"
	}

	local rec2 = Board:file("lost_contact", 9, 9, 9, 99, "guard_c", 0)

	Dispatch._inflight[rec2.id] = {
		so_id = "ESAI_zz",
		unit = other
	}

	Dispatch:_release(rec2)

	T.ok(other._objective ~= nil, "a reassigned guard is left alone")
	T.eq(other._objective.type, "security", "…with its new objective intact")

	Dispatch:cancel_all()
	Board:disarm()
end
