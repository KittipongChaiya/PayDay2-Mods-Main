-- Auto Loot Bots :: capability-probe layer (v4 core)
--
-- The v4 modules add many behaviours whose native PAYDAY 2 API may or may not be
-- present in a given game build / mod set (ECMJammerBase, TimerGui, deployable
-- spawn/sync, interaction elements, ...). Rather than call an absent global and
-- crash, each module declares the capabilities it needs; this layer feature-
-- detects them once per heist and lets a module cleanly self-disable where the
-- API is missing. That is how "act whenever technically supported" becomes a
-- deterministic gate instead of a placeholder.
--
-- Probes are registered at load time (idempotent by name, latest wins, mirroring
-- the event bus) and evaluated by detect() on heist start. Each probe is pcall-
-- guarded, so a probe that touches a missing global degrades to "unsupported"
-- and never stops the others. Pure Lua aside from the (optional) globals a probe
-- itself inspects, so it runs under the headless harness.

local ALB = _G.AutoLootBots

ALB.capabilities = ALB.capabilities or {}
local CAP = ALB.capabilities

CAP._probes = CAP._probes or {}    -- name -> probe fn
CAP._results = CAP._results or {}  -- name -> boolean (populated by detect)

-- Declare capability `name`, detected by `probe` (returns truthy when available).
-- Idempotent by name: a later registration replaces the probe.
function CAP:register(name, probe)
	if type(name) ~= "string" or name == "" then return end
	if type(probe) ~= "function" then return end
	self._probes[name] = probe
end

-- Evaluate every registered probe once and cache the boolean result. Guarded so a
-- probe hitting an absent global counts as unsupported without breaking detection
-- of the rest. Returns the number of supported capabilities.
function CAP:detect()
	local supported = 0
	for name, probe in pairs(self._probes) do
		local ok, res = pcall(probe)
		local yes = (ok and res) and true or false
		self._results[name] = yes
		if yes then supported = supported + 1 end
	end
	ALB.logger:info(ALB.logger.SUB.boot, nil, "capabilities: %d/%d supported",
		supported, self:_count())
	return supported
end

function CAP:_count()
	local n = 0
	for _ in pairs(self._probes) do n = n + 1 end
	return n
end

-- True only when the capability was registered AND its probe passed at the last
-- detect(). Unknown or not-yet-detected capabilities are unsupported.
function CAP:supported(name)
	return self._results[name] == true
end

-- Shallow copy of the last detection results (name -> boolean) for debug/stats.
function CAP:report()
	local out = {}
	for name, yes in pairs(self._results) do out[name] = yes end
	return out
end

-- Drop cached detection results (keeps registrations) so the next detect() re-runs
-- fresh. Called on heist teardown; registrations are module declarations and
-- persist for the session.
function CAP:reset()
	self._results = {}
end
