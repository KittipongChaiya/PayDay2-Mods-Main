-- Stacker And Collector :: hook installation

local mock = _G.__SNC_mock
local T = _G.__SNC_T

-- Stand-ins for the two game classes, with the methods the mod attaches to.
local function install_classes()
	_G.TweakData = {
		init = function()
		end
	}
	_G.PlayerManager = {
		add_special = function()
		end,
		can_pickup_equipment = function()
		end
	}
end

local function fresh()
	mock.install_hooks()
	install_classes()

	local tweak = mock.tweak_data()

	return mock.fresh(tweak), tweak
end

T.test("all three hooks are attached", function()
	local SNC = fresh()

	T.eq(SNC.hooks:install(), 3)
	T.truthy(mock.attachment("StackerAndCollector_TweakDataInit"))
	T.truthy(mock.attachment("StackerAndCollector_AddSpecial"))
	T.truthy(mock.attachment("StackerAndCollector_CanPickup"))
end)

T.test("the tweak-data hook is a post-hook and the player hooks are pre-hooks", function()
	local SNC = fresh()

	SNC.hooks:install()
	T.eq(mock.attachment("StackerAndCollector_TweakDataInit").kind, "PostHook")
	T.eq(mock.attachment("StackerAndCollector_AddSpecial").kind, "PreHook")
	T.eq(mock.attachment("StackerAndCollector_CanPickup").kind, "PreHook")
end)

T.test("installing repeatedly attaches nothing twice", function()
	local SNC = fresh()

	SNC.hooks:install()

	local count = #mock.attached

	T.eq(SNC.hooks:install(), 0, "second call attaches nothing new")
	T.eq(#mock.attached, count)
end)

T.test("a missing class is skipped, not fatal", function()
	local SNC = fresh()

	_G.PlayerManager = nil
	T.eq(SNC.hooks:install(), 1, "only the tweak-data hook could be attached")
	T.nil_(mock.attachment("StackerAndCollector_AddSpecial"))
end)

T.test("a class missing one method still gets the other hook", function()
	local SNC = fresh()

	_G.PlayerManager.can_pickup_equipment = nil
	T.eq(SNC.hooks:install(), 2)
	T.truthy(mock.attachment("StackerAndCollector_AddSpecial"))
	T.nil_(mock.attachment("StackerAndCollector_CanPickup"))
end)

T.test("a later install picks up a class that has since appeared", function()
	local SNC = fresh()

	_G.PlayerManager = nil
	SNC.hooks:install()
	install_classes()
	T.eq(SNC.hooks:install(), 2, "the two player hooks attach on the second pass")
end)

T.test("no Hooks API means no crash", function()
	local SNC = fresh()
	local api = _G.Hooks

	_G.Hooks = nil
	T.eq(SNC.hooks:install(), 0)
	_G.Hooks = api
end)

T.test("a throwing Hooks API is survived", function()
	local SNC = fresh()

	_G.Hooks.PostHook = function()
		error("boom")
	end

	T.eq(SNC.hooks:install(), 2, "the two pre-hooks still attach")
	mock.install_hooks()
end)

T.test("the tweak-data callback patches the instance it is given", function()
	local SNC, tweak = fresh()

	SNC.hooks:install()
	SNC.patch:restore(tweak)
	T.nil_(tweak.equipments.specials.planks.max_quantity)
	mock.attachment("StackerAndCollector_TweakDataInit").fn(tweak)
	T.eq(tweak.equipments.specials.planks.max_quantity, 100)
end)

T.test("the add_special callback reads the name from either field", function()
	local SNC, tweak = fresh()
	local specials = tweak.equipments.specials

	SNC.hooks:install()

	local fn = mock.attachment("StackerAndCollector_AddSpecial").fn

	specials.late_key_a = {
		icon = "equipment_generic_key"
	}
	specials.late_key_b = {
		icon = "equipment_generic_key"
	}

	fn(nil, {
		name = "late_key_a"
	})
	fn(nil, {
		equipment = "late_key_b"
	})
	T.eq(specials.late_key_a.max_quantity, 100)
	T.eq(specials.late_key_b.max_quantity, 100)
end)

T.test("the player callbacks tolerate junk arguments", function()
	local SNC = fresh()

	SNC.hooks:install()

	local add = mock.attachment("StackerAndCollector_AddSpecial").fn
	local pickup = mock.attachment("StackerAndCollector_CanPickup").fn

	add(nil, nil)
	add(nil, "not a table")
	add(nil, {})
	pickup(nil, nil)
	pickup(nil, 42)
end)

T.test("install patches tweak data that already exists", function()
	local SNC, tweak = fresh()

	-- The post-hook can never fire for an instance built before we loaded.
	SNC.hooks:install()
	T.eq(tweak.equipments.specials.planks.max_quantity, 100)
end)
