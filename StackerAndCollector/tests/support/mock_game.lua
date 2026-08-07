-- Stacker And Collector :: headless test support -- game stand-ins
--
-- Two things live here:
--
--   1. Just enough of the SuperBLT/PAYDAY 2 environment for the mod's modules to
--      load and run: ModPath, SavePath, log, and a Hooks table that records what
--      was attached instead of attaching it.
--
--   2. A faithful transcription of the vanilla equipment functions from
--      lib/managers/playermanager.lua (add_special :4684, has_special_equipment
--      :4828, _can_pickup_special_equipment :4832, can_pickup_equipment :4843,
--      remove_special :4867). The behavioural tests run the mod's patched tweak
--      data through THAT code rather than through a re-statement of what we
--      believe it does -- which is the only way a test can show the patch has
--      the effect claimed. Application:digest_value is the identity here; in
--      game it obfuscates the stored integer and is symmetric, so the arithmetic
--      is unchanged.

local mock = {}

mock.root = "."

function mock.set_root(root)
	mock.root = root
end

-- ---------------------------------------------------------------- environment

mock.log_lines = {}

function mock.install_env()
	_G.ModPath = mock.root .. "/"
	_G.SavePath = _G.__SNC_SAVEPATH or (mock.root .. "/tests/tmp/")

	_G.log = function(line)
		mock.log_lines[#mock.log_lines + 1] = tostring(line)
	end
end

-- A Hooks table with the same call shape as SuperBLT's. Nothing is patched into
-- place; every attachment is recorded so the tests can assert on it and invoke
-- the callback directly.
function mock.install_hooks()
	mock.attached = {}

	_G.Hooks = {
		PostHook = function(_, class, method, id, fn)
			mock.attached[#mock.attached + 1] = {
				kind = "PostHook",
				class = class,
				method = method,
				id = id,
				fn = fn
			}
		end,
		PreHook = function(_, class, method, id, fn)
			mock.attached[#mock.attached + 1] = {
				kind = "PreHook",
				class = class,
				method = method,
				id = id,
				fn = fn
			}
		end,
		Add = function(_, event, id, fn)
			mock.attached[#mock.attached + 1] = {
				kind = "Add",
				event = event,
				id = id,
				fn = fn
			}
		end
	}
end

function mock.attachment(id)
	for _, entry in ipairs(mock.attached or {}) do
		if entry.id == id then
			return entry
		end
	end

	return nil
end

-- ------------------------------------------------------------------- fixtures

-- A cut-down tweak_data covering every shape the catalog and the patch have to
-- tell apart. Values are copied from lib/tweak_data/equipmentstweakdata.lua.
function mock.tweak_data()
	local barcodes = {
		"barcode_downtown",
		"barcode_brickell"
	}

	return {
		equipments = {
			specials = {
				-- The classic one-slot mission item: neither quantity nor
				-- max_quantity (equipmentstweakdata.lua:255).
				bank_manager_key = {
					icon = "equipment_bank_manager_key",
					sync_possession = true,
					transfer_quantity = 4
				},
				planks = {
					icon = "equipment_planks",
					sync_possession = true,
					transfer_quantity = 4
				},
				-- Already stackable: quantity is how much a C4 bag hands over
				-- per interaction, so it must survive the patch untouched.
				c4 = {
					icon = "pd2_c4",
					quantity = 4,
					sync_possession = true,
					transfer_quantity = 8
				},
				cable_tie = {
					icon = "equipment_cable_ties",
					max_quantity = 10,
					quantity = 2
				},
				barcode_downtown = {
					avoid_tranfer = true,
					sync_possession = true,
					shares_pickup_with = barcodes
				},
				barcode_brickell = {
					avoid_tranfer = true,
					sync_possession = true,
					shares_pickup_with = barcodes
				},
				-- Carriable, and holds a player rule while you have it.
				gold = {
					icon = "equipment_gold",
					player_rule = "no_run"
				},
				-- Cook Off. Gated by a self-block on its pickup rather than by
				-- capacity (interactiontweakdata.lua:246).
				caustic_soda = {
					icon = "equipment_caustic_soda",
					sync_possession = true,
					transfer_quantity = 4
				},
				-- The one genuinely cross-item block in the vanilla tables.
				tape = {
					icon = "equipment_tape"
				},
				fingerprint = {
					icon = "equipment_fingerprint"
				},
				-- Player attributes granted by skills, not objects.
				body_armor = {
					description_id = "des_body_armor"
				},
				toolset = {
					description_id = "des_toolset"
				}
			}
		},
		interaction = {
			bank_manager_key_take = {
				special_equipment = "bank_manager_key"
			},
			plank_place = {
				special_equipment = "planks",
				equipment_consume = true
			},
			c4_take = {
				special_equipment = "c4"
			},
			hostage_tie = {
				special_equipment = "cable_tie"
			},
			read_barcode = {
				special_equipment = "barcode_downtown",
				possible_special_equipment = {
					"barcode_brickell"
				}
			},
			gold_take = {
				special_equipment = "gold"
			},
			-- The sentinel some interactions carry; there is no equipment
			-- definition behind it.
			empty_slot = {
				special_equipment = "nothing"
			},
			-- Pickups that refuse to offer themselves while you hold what they
			-- give. This, not capacity, is the usual one-per-slot gate.
			caustic_soda = {
				text_id = "hud_int_take_caustic_soda",
				special_equipment_block = "caustic_soda"
			},
			stash_planks_pickup = {
				special_equipment_block = "planks"
			},
			-- The consume side of the Cook Off loop.
			methlab_caustic_cooler = {
				special_equipment = "caustic_soda"
			},
			-- Requires equipment of its own, so its block is real mission logic
			-- rather than a stack limit (interactiontweakdata.lua, bex heist).
			bex_take_cupprint = {
				special_equipment = "tape",
				special_equipment_block = "fingerprint"
			},
			-- An exclusive group: blocks on every member, including itself.
			pku_barcode_downtown = {
				special_equipment_block = {
					"barcode_downtown",
					"barcode_brickell"
				}
			}
		}
	}
end

-- BaseInteractionExt:can_select, blocker check only (interactionext.lua:238-254).
-- This is the gate that decides whether the prompt appears at all.
function mock.interaction(tweak, key)
	local ext = {
		_tweak_data = tweak.interaction[key]
	}

	function ext:can_select(pm)
		local blockers

		if type(self._tweak_data.special_equipment_block) == "string" then
			blockers = {
				self._tweak_data.special_equipment_block
			}
		else
			blockers = self._tweak_data.special_equipment_block
		end

		if blockers then
			for _, blocker in pairs(blockers) do
				if pm:has_special_equipment(blocker) then
					return false
				end
			end
		end

		return true
	end

	return ext
end

-- ------------------------------------------------- vanilla PlayerManager logic

local PM = {}
PM.__index = PM

-- Transcribed from lib/managers/playermanager.lua. Only the presentation calls
-- (HUD, network) are replaced -- by recorders, so the tests can assert that each
-- consumption syncs exactly once.
function mock.player_manager(tweak)
	local self = setmetatable({}, PM)
	self.tweak = tweak
	self._equipment = {
		specials = {}
	}
	self.hud = {}
	self.synced = {}
	self.removed = {}
	self.rules = {}

	return self
end

-- Stand-ins for the upgrade lookups; no skills are equipped in these tests.
function PM:_equipped_upgrade_value()
	return 0
end

function PM:upgrade_value()
	return 0
end

function PM:has_category_upgrade()
	return false
end

function PM:set_player_rule(rule, value)
	self.rules[rule] = value
end

-- playermanager.lua:4684
function PM:add_special(params)
	local tweak_data = self.tweak
	local name = params.equipment or params.name

	if not tweak_data.equipments.specials[name] then
		return
	end

	local equipment = tweak_data.equipments.specials[name]
	local special_equipment = self._equipment.specials[name]
	local respawn = params.amount and true or false
	local amount = params.amount or equipment.quantity
	local extra = self:_equipped_upgrade_value(equipment) + self:upgrade_value(name, "quantity")
	local is_cable_tie = name == "cable_tie"

	if special_equipment then
		if equipment.max_quantity or equipment.quantity or params.transfer and equipment.transfer_quantity or params.dropped_out then
			local dedigested_amount = special_equipment.amount or 1
			local max_amount

			if not params.dropped_out then
				if params.transfer then
					max_amount = equipment.transfer_quantity or 1

					if equipment.max_quantity or equipment.quantity then
						max_amount = math.max(max_amount, (equipment.max_quantity or equipment.quantity) + extra)
					end
				else
					max_amount = (equipment.max_quantity or equipment.quantity) + extra
				end
			end

			local new_amount = self:has_category_upgrade(name, "quantity_unlimited") and -1 or params.dropped_out and dedigested_amount + amount or math.min(dedigested_amount + amount, max_amount)
			special_equipment.amount = new_amount
			self.hud[name] = new_amount
			self.synced[#self.synced + 1] = {
				name = name,
				amount = new_amount
			}
		end

		return
	end

	local quantity

	if is_cable_tie or not params.transfer and not params.dropped_out then
		quantity = self:has_category_upgrade(name, "quantity_unlimited") and -1 or equipment.quantity and (respawn and math.min(params.amount, (equipment.max_quantity or equipment.quantity or 1) + extra) or equipment.quantity and math.min(amount + extra, (equipment.max_quantity or equipment.quantity or 1) + extra))
	else
		quantity = params.amount
	end

	self.hud[name] = quantity or not equipment.avoid_tranfer and 1 or nil
	self.synced[#self.synced + 1] = {
		name = name,
		amount = quantity
	}
	self._equipment.specials[name] = {
		amount = quantity or nil,
		is_cable_tie = is_cable_tie
	}

	if equipment.player_rule then
		self:set_player_rule(equipment.player_rule, true)
	end
end

-- playermanager.lua:4828
function PM:has_special_equipment(name)
	return self._equipment.specials[name]
end

-- playermanager.lua:4832
function PM:_can_pickup_special_equipment(special_equipment, name)
	if special_equipment.amount then
		local equipment = self.tweak.equipments.specials[name]
		local extra = self:_equipped_upgrade_value(equipment)

		return special_equipment.amount < (equipment.max_quantity or equipment.quantity or 1) + extra, not not equipment.max_quantity
	end

	return false
end

-- playermanager.lua:4843
function PM:can_pickup_equipment(name)
	local special_equipment = self._equipment.specials[name]

	if special_equipment then
		return self:_can_pickup_special_equipment(special_equipment, name)
	else
		local equipment = self.tweak.equipments.specials[name]

		if equipment and equipment.shares_pickup_with then
			for _, special_equipment_name in ipairs(equipment.shares_pickup_with) do
				if special_equipment_name ~= name then
					special_equipment = self._equipment.specials[special_equipment_name]

					if special_equipment and not self:_can_pickup_special_equipment(special_equipment, name) then
						return false
					end
				end
			end
		end
	end

	return true
end

-- playermanager.lua:4867
function PM:remove_special(name)
	local special_equipment = self._equipment.specials[name]

	if not special_equipment then
		return
	end

	local special_amount = special_equipment.amount

	if special_amount and special_amount ~= -1 then
		special_amount = math.max(0, special_amount - 1)
		self.hud[name] = special_amount
		self.synced[#self.synced + 1] = {
			name = name,
			amount = special_amount
		}
		special_equipment.amount = special_amount
	end

	if not special_amount or special_amount == 0 then
		self.hud[name] = nil
		self.removed[#self.removed + 1] = name
		self._equipment.specials[name] = nil

		local equipment = self.tweak.equipments.specials[name]

		if equipment.player_rule then
			self:set_player_rule(equipment.player_rule, false)
		end
	end
end

-- Convenience for the tests: how many of `name` the player is holding.
function PM:count(name)
	local entry = self._equipment.specials[name]

	if not entry then
		return 0
	end

	return entry.amount or 1
end

-- --------------------------------------------------------------- mod plumbing

-- Load the mod fresh: drop the namespace, re-run init.lua, and point it at a
-- known tweak_data. Every test starts from here so none can be affected by
-- another's settings.
function mock.fresh(tweak)
	_G.StackerAndCollector = nil
	_G.tweak_data = tweak

	dofile(mock.root .. "/lua/init.lua")

	local SNC = _G.StackerAndCollector
	-- Settings are not read from disk in tests; each test sets what it needs.
	for key, spec in pairs(SNC.config.SPEC) do
		SNC.config.settings[key] = spec.default
	end

	SNC.log.sink = function() end

	return SNC
end

return mock
