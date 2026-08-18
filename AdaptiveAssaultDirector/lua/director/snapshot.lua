-- Adaptive Assault Director :: the only module that reads the engine. Every
-- read is guarded; any missing object returns nil, which the controller
-- treats as dormancy. Engine units are validated with alive() before member
-- access (repo lesson: commit 3dafe9d).

local AAD = _G.AdaptiveAssaultDirector
local U = AAD.util
local SN = {}
AAD.snapshot = SN

function SN.collect(managers)
	if not (managers and managers.groupai and managers.enemy and managers.statistics) then
		return nil
	end

	if not (managers.groupai.state and managers.enemy.all_enemies and managers.statistics.session_total_kills) then
		return nil
	end

	local state = managers.groupai:state()

	if not (state and state.num_alive_players and state.all_player_criminals) then
		return nil
	end

	local enemies = managers.enemy:all_enemies()
	local kills = managers.statistics:session_total_kills()

	if type(enemies) ~= "table" or type(kills) ~= "number" then
		return nil
	end

	local players = state:all_player_criminals()
	local alive_players = state:num_alive_players()

	if type(players) ~= "table" or type(alive_players) ~= "number" then
		return nil
	end

	local health_sum, health_n = 0, 0

	for _, u_data in pairs(players) do
		local unit = u_data.unit

		if alive(unit) and unit.character_damage then
			local dmg = unit:character_damage()

			if dmg and dmg.health_ratio then
				local r = dmg:health_ratio()

				if type(r) == "number" then
					health_sum = health_sum + U.clamp(r, 0, 1)
					health_n = health_n + 1
				end
			end
		end
	end

	return {
		alive_players = alive_players,
		health_avg = health_n > 0 and health_sum / health_n or nil,
		downs = state._downs_during_assault or 0,
		kills = kills,
		police = U.count(enemies),
	}
end
