-- Enhanced Stealth AI -- difficulty profiles.
--
-- DESIGN LAW (plan r2 §5.1): difficulty scales the QUALITY of the security
-- response before it scales perception. Across the whole range perception moves
-- +10% range / +6 deg half-angle / -10% reaction floor, while the response
-- levers move 2.4x - 3.0x. `test_profiles` fails the build if that inverts.
--
-- Vanilla stealth baseline, from charactertweakdata.lua:9683-9688
--   presets.detection.normal.ntl = { dis_max = 4000, angle_max = 60, delay = {0.2, 2.0} }
-- Vanilla ALARMED baseline, from charactertweakdata.lua:9656-9662
--   presets.detection.normal.idle = { dis_max = 10000, angle_max = 120, delay = {0, 0} }

local ESAI = _G.EnhancedStealthAI

local Profiles = {}

ESAI.Profiles = Profiles

-- Source-of-truth vanilla numbers, used by the fairness assertions.
Profiles.VANILLA_NTL = {
	dis_max = 4000,
	angle_max = 60,
	delay_min = 0.2,
	delay_max = 2.0
}

Profiles.VANILLA_IDLE = {
	dis_max = 10000,
	angle_max = 120,
	delay_min = 0,
	delay_max = 0
}

Profiles.ORDER = {
	"vanilla_plus",
	"tactical",
	"hardcore"
}

Profiles.DEFS = {
	vanilla_plus = {
		id = "vanilla_plus",
		name_id = "esai_profile_vanilla_plus",

		-- 1. anomaly sources
		src_lost_contact = true,
		src_pager_bluff = false,
		src_camera = false,

		-- 2. investigation persistence
		anomaly_lifetime = 25,
		investigate_dwell = 6,
		reinvestigate_max = 0,

		-- 3. escalation speed
		dispatch_delay = 5.0,
		pager_calls = 2,

		-- 4. response budget
		max_concurrent = 1,
		dispatch_radius = 2500,

		-- 5. perception (deliberately flat vs vanilla)
		dis_max = 4000,
		angle_max = 60,
		delay_min = 0.2,
		delay_max = 2.0,

		-- evidence gate
		lost_contact_threshold = 0.6
	},
	tactical = {
		id = "tactical",
		name_id = "esai_profile_tactical",

		src_lost_contact = true,
		src_pager_bluff = true,
		src_camera = false,

		anomaly_lifetime = 40,
		investigate_dwell = 10,
		reinvestigate_max = 1,

		dispatch_delay = 3.5,
		pager_calls = 2,

		max_concurrent = 2,
		dispatch_radius = 4000,

		dis_max = 4200,
		angle_max = 63,
		delay_min = 0.19,
		delay_max = 1.95,

		lost_contact_threshold = 0.55
	},
	hardcore = {
		id = "hardcore",
		name_id = "esai_profile_hardcore",

		src_lost_contact = true,
		src_pager_bluff = true,
		src_camera = true,

		anomaly_lifetime = 60,
		investigate_dwell = 14,
		reinvestigate_max = 2,

		dispatch_delay = 2.0,
		pager_calls = 3,

		max_concurrent = 3,
		dispatch_radius = 6000,

		dis_max = 4400,
		angle_max = 66,
		delay_min = 0.18,
		delay_max = 1.9,

		lost_contact_threshold = 0.5
	}
}

-- Constants shared by every profile. Not user-tunable.
Profiles.SHARED = {
	-- E5 camera handoff (plan r2 §4.4). Threshold expressed in vanilla's own
	-- 6-band quantisation, mirroring securitycamera.lua:783.
	camera_bands = 6,
	camera_arm_band = 5,
	camera_episode_window = 20,
	camera_handoff_cooldown = 90,

	-- E1 board
	board_capacity = 8,
	board_sweep_interval = 1.0,

	-- E2 dispatch
	interrupt_dis = 700,
	so_poll_interval = 0.5,
	dispatch_timeout = 45
}

function Profiles.exists(id)
	return Profiles.DEFS[id] ~= nil
end

function Profiles.get(id)
	return Profiles.DEFS[id]
end

-- Ordinal position, used by the response-dominance test.
function Profiles.index_of(id)
	for i, pid in ipairs(Profiles.ORDER) do
		if pid == id then
			return i
		end
	end

	return nil
end

return Profiles
