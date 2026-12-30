--!strict
-- Pure target selection for TargetingController: screen-space scoring,
-- hysteresis (keep the current target while it stays inside the sticky
-- radius) and manual switching. No Instances.
--
-- Screen distances are normalised by the shorter viewport side, matching
-- Config.Targeting.ScreenRadius / StickyRadius.

local TargetSelect = {}

export type Entry = {
	Key: string, -- stable id of the candidate
	ScreenDist: number, -- normalised distance from the aim centre (crosshair / cursor)
	OnScreen: boolean, -- in front of the camera and inside the viewport
	Visible: boolean, -- line of sight (or revealed by a scan)
	Distance: number, -- studs from the walker (already filtered to range)
}

export type Options = {
	ScreenRadius: number,
	StickyRadius: number,
	Manual: boolean, -- current target was picked with SwitchTarget
	Attempting: boolean, -- a lock attempt (Acquiring / Locking / Locked) is running on the current target
}

-- Normalised distance between a viewport point and the aim centre.
function TargetSelect.ScreenDistance(point: Vector2, centre: Vector2, viewport: Vector2): number
	local shorter = math.max(math.min(viewport.X, viewport.Y), 1)
	return (point - centre).Magnitude / shorter
end

-- Lower is better. Screen distance dominates; range breaks near-ties so the
-- closer of two overlapping targets wins.
function TargetSelect.Score(entry: Entry, range: number): number
	return entry.ScreenDist + 0.05 * math.clamp(entry.Distance / math.max(range, 1), 0, 1)
end

local function find(entries: { Entry }, key: string?): Entry?
	if key == nil then
		return nil
	end
	for _, entry in entries do
		if entry.Key == key then
			return entry
		end
	end
	return nil
end

-- Best candidate under the crosshair (inside ScreenRadius), if any.
function TargetSelect.Best(entries: { Entry }, screenRadius: number, range: number): Entry?
	local best: Entry? = nil
	local bestScore = math.huge
	for _, entry in entries do
		if entry.OnScreen and entry.Visible and entry.ScreenDist <= screenRadius then
			local score = TargetSelect.Score(entry, range)
			if score < bestScore then
				best = entry
				bestScore = score
			end
		end
	end
	return best
end

-- Picks the candidate to report this frame. Returns its key (or nil) and
-- whether it is "in cone" (inside the sticky radius with line of sight), which
-- is what TargetLock needs to start or continue a lock.
--   * The current target is kept while it stays inside StickyRadius (hysteresis),
--     so small crosshair movements never flip between neighbouring objects.
--   * During a lock attempt the current target is kept even outside the cone;
--     TargetLock's grace timer decides when the lock is lost.
--   * A manually switched target is kept while it stays on screen, unless the
--     crosshair is placed over a different target.
--   * Otherwise the best target inside ScreenRadius is chosen.
-- `entries` must only contain valid candidates (alive and in range).
function TargetSelect.Choose(entries: { Entry }, currentKey: string?, options: Options, range: number): (string?, boolean)
	local current = find(entries, currentKey)
	local best = TargetSelect.Best(entries, options.ScreenRadius, range)
	if current then
		local inCone = current.OnScreen and current.Visible and current.ScreenDist <= options.StickyRadius
		if inCone then
			return current.Key, true
		end
		if options.Attempting then
			return current.Key, false
		end
		if options.Manual and current.OnScreen and current.Visible and (best == nil or best.Key == current.Key) then
			return current.Key, false
		end
	end
	if best then
		return best.Key, best.ScreenDist <= options.StickyRadius
	end
	return nil, false
end

-- Next candidate for SwitchTarget: cycles through the visible on-screen
-- candidates ordered by screen distance, starting after the current one.
function TargetSelect.Next(entries: { Entry }, currentKey: string?, range: number): string?
	local list: { Entry } = {}
	for _, entry in entries do
		if entry.OnScreen and entry.Visible then
			table.insert(list, entry)
		end
	end
	if #list == 0 then
		return nil
	end
	table.sort(list, function(a: Entry, b: Entry): boolean
		local sa, sb = TargetSelect.Score(a, range), TargetSelect.Score(b, range)
		if sa == sb then
			return a.Key < b.Key
		end
		return sa < sb
	end)
	for i, entry in list do
		if entry.Key == currentKey then
			return list[(i % #list) + 1].Key
		end
	end
	return list[1].Key
end

return TargetSelect
