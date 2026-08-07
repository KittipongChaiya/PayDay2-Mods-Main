-- Stacker And Collector :: game hook entry point
--
-- Attached to two load points in mod.txt -- lib/tweak_data/tweakdata and
-- lib/managers/playermanager -- so that by the time each one runs, the class it
-- brought into existence can be hooked. init.lua only ever runs its body once;
-- hooks:install() is safe to call repeatedly and picks up whatever is newly
-- available.

dofile(ModPath .. "lua/init.lua")

if _G.StackerAndCollector and _G.StackerAndCollector.hooks then
	_G.StackerAndCollector.hooks:install()
end
