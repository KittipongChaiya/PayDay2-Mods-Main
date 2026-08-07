-- Auto Loot Bots :: the version is stated in three places and they must agree
--
-- `mod.txt` is what SuperBLT shows the player and what other mods read to decide
-- whether a compatible version is installed. `ALB.VERSION` is what the boot line
-- and every bug report carry. `CHANGELOG.md` is what a reader believes.
--
-- Those three drifted: the mod shipped through five v5 phases while `mod.txt` and
-- `ALB.VERSION` both still read 4.1.0-dev and the changelog headed at 5.0.0-dev.
-- Nothing broke, which is exactly why nobody noticed -- a stale version is only
-- ever discovered by someone trying to reproduce a report against the wrong tree.
--
-- v5.7 makes the version part of the compatibility surface: an external combat-AI
-- provider negotiates against it. A version string that lies is now a functional
-- defect, so it gets a test rather than a promise.

local T = _G.__ALB_T

local root = _G.__ALB_ROOT or "."

local function read(rel)
	local f = io.open(root .. "/" .. rel, "r")
	if not f then return nil end
	local body = f:read("*a")
	f:close()
	-- The repo ships CRLF. Normalising here keeps a stray carriage return from
	-- making a pattern match nothing, which would be a test defending nothing.
	return (body:gsub("\r", ""))
end

local function mod_txt_version()
	local body = assert(read("mod.txt"), "could not read mod.txt")
	return body:match('"version"%s*:%s*"([^"]+)"')
end

local function init_version()
	local body = assert(read("lua/init.lua"), "could not read init.lua")
	return body:match('ALB%.VERSION%s*=%s*"([^"]+)"')
end

local function changelog_version()
	local body = assert(read("CHANGELOG.md"), "could not read CHANGELOG.md")
	-- The first `## ` heading is the version in progress.
	return body:match("\n## ([%w%.%-]+)")
end

T.test("mod.txt states a version", function()
	T.truthy(mod_txt_version(), "no version field in mod.txt")
end)

T.test("ALB.VERSION matches mod.txt", function()
	-- These two are read by different audiences -- the launcher and the log -- so
	-- a mismatch sends a bug reporter and a maintainer to different trees.
	T.eq(init_version(), mod_txt_version(),
		"ALB.VERSION and mod.txt disagree")
end)

T.test("the changelog head matches the shipped version", function()
	T.eq(changelog_version(), mod_txt_version(),
		"the top changelog heading names a different version than mod.txt")
end)

T.test("the version parses as major.minor.patch", function()
	-- The provider contract negotiates on the numeric part, so it has to exist.
	local v = mod_txt_version()
	local major, minor, patch = v:match("^(%d+)%.(%d+)%.(%d+)")
	T.truthy(major and minor and patch, "unparseable version: " .. tostring(v))
end)
