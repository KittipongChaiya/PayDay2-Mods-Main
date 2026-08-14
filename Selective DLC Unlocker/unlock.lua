SelectiveDlcUnlockerOriginalChecks = SelectiveDlcUnlockerOriginalChecks or {}

local function hook_dlc_manager(class_name)
    local manager_class = rawget(_G, class_name)
    if not manager_class or not manager_class._check_dlc_data then
        return
    end

    local original = SelectiveDlcUnlockerOriginalChecks[class_name] or manager_class._check_dlc_data
    SelectiveDlcUnlockerOriginalChecks[class_name] = original

    function manager_class:_check_dlc_data(dlc_data)
        return SelectiveDlcUnlocker ~= nil and SelectiveDlcUnlocker:unlock_dlc(dlc_data) or original(self, dlc_data)
    end
end

for _, class_name in ipairs({ "WINDLCManager", "WinSteamDLCManager", "WinEpicDLCManager" }) do
    hook_dlc_manager(class_name)
end
