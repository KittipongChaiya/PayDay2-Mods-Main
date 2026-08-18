-- Objective Intelligence Highlight :: tracked target set
--
-- Holds what is currently highlighted and turns "here is what should be
-- highlighted now" into the three lists the presentation layer acts on: added,
-- removed, changed. Everything downstream of here only ever sees deltas, which
-- is why a heist with fifty tracked targets does no work in a frame where
-- nothing moved.
--
-- Pure: targets are opaque records. The registry never touches a unit, so the
-- whole diffing behaviour is testable headlessly.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log

OIH.registry = OIH.registry or {}
local Registry = OIH.registry

Registry._targets = Registry._targets or {}
Registry._count = Registry._count or 0

-- A target record. `key` identifies the thing being highlighted (a unit key for
-- a contour, a waypoint id for a marker); the remaining fields are what a change
-- is measured against.
local function differs(a, b)
	return a.category ~= b.category
		or a.render ~= b.render
		or a.pos_key ~= b.pos_key
end

function Registry:reset()
	self._targets = {}
	self._count = 0
end

function Registry:get(key)
	return self._targets[key]
end

function Registry:count()
	return self._count
end

-- Every tracked target, in a deterministic order. Diagnostics only.
function Registry:keys()
	local out = {}
	for key in pairs(self._targets) do out[#out + 1] = tostring(key) end
	table.sort(out)
	return out
end

-- Reconcile against `desired` (key -> target record) and return the deltas.
--
-- The cap is a safety net rather than a feature: reaching it means classification
-- has gone wrong somewhere upstream, and truncating deterministically keeps that
-- a visual problem instead of a frame-rate one. The truncation is logged, never
-- silent.
function Registry:apply(desired)
	desired = type(desired) == "table" and desired or {}

	local added, removed, changed = {}, {}, {}
	local kept = {}
	local accepted = 0
	local overflow = 0

	-- Deterministic acceptance order so the cap cuts the same targets every time
	-- rather than whichever pairs() happened to reach first.
	local keys = {}
	for key in pairs(desired) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)

	for _, key in ipairs(keys) do
		if accepted >= C.TUNING.max_targets then
			overflow = overflow + 1
		else
			accepted = accepted + 1
			local have = self._targets[key]

			-- Store a copy, never the caller's record. The registry outlives the
			-- evaluation pass that produced the candidate, so keeping the caller's
			-- table would both mutate its input and pin whatever else that table
			-- happens to reference.
			local want = {}
			for field, value in pairs(desired[key]) do want[field] = value end
			want.previous = nil

			kept[key] = want
			if not have then
				added[#added + 1] = want
			elseif differs(have, want) then
				-- A flattened snapshot, not the stored record. Attaching `have`
				-- directly would make every kept target hold the one before it, and
				-- the chain would grow for the whole heist. The presenter only needs
				-- enough to undo the previous presentation.
				want.previous = {
					key = have.key,
					unit = have.unit,
					category = have.category,
					render = have.render,
					position = have.position,
				}
				changed[#changed + 1] = want
			end
		end
	end

	for key, have in pairs(self._targets) do
		if not kept[key] then
			removed[#removed + 1] = have
		end
	end

	self._targets = kept
	self._count = accepted

	if overflow > 0 then
		Log:warn("target cap of %d reached; %d further target(s) not highlighted this pass",
			C.TUNING.max_targets, overflow)
	end

	return { added = added, removed = removed, changed = changed, overflow = overflow }
end

-- Drop everything and report it as removed, so the presentation layer can undo
-- what it applied. Used on teardown and when the mod is switched off.
function Registry:clear()
	local removed = {}
	for _, target in pairs(self._targets) do removed[#removed + 1] = target end
	self._targets = {}
	self._count = 0
	return { added = {}, removed = removed, changed = {}, overflow = 0 }
end

return Registry
