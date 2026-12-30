--!strict
-- Shared RaycastParams management for the piloting controllers. Keeps one
-- exclusion list of every player character (refreshed when characters spawn
-- or despawn, never per frame) and lets each user add its own extra
-- instances (own walker model, the Walkers folder ...). FilterDescendantsInstances
-- is only reassigned when something actually changed, so per-frame queries
-- allocate nothing.

local Players = game:GetService("Players")

local QueryFilter = {}

export type Filter = {
	Params: RaycastParams,
	Extras: { Instance },
	Version: number,
}

local characters: { Instance } = {}
local version = 0
local started = false

local function rebuild()
	table.clear(characters)
	for _, player in Players:GetPlayers() do
		local character = player.Character
		if character then
			table.insert(characters, character)
		end
	end
	version += 1
end

local function watchPlayer(player: Player)
	player.CharacterAdded:Connect(rebuild)
	player.CharacterRemoving:Connect(function()
		task.defer(rebuild)
	end)
end

local function start()
	if started then
		return
	end
	started = true
	for _, player in Players:GetPlayers() do
		watchPlayer(player)
	end
	Players.PlayerAdded:Connect(watchPlayer)
	Players.PlayerRemoving:Connect(function()
		task.defer(rebuild)
	end)
	rebuild()
end

-- Creates a filter that excludes every character plus `extras`.
function QueryFilter.new(extras: { Instance }?, ignoreWater: boolean?): Filter
	start()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = ignoreWater == true
	local filter: Filter = { Params = params, Extras = extras or {}, Version = -1 }
	return filter
end

-- Replaces the extra exclusions (e.g. when the piloted walker changes).
function QueryFilter.SetExtras(filter: Filter, extras: { Instance })
	filter.Extras = extras
	filter.Version = -1
end

-- Returns up-to-date RaycastParams for this filter.
function QueryFilter.Get(filter: Filter): RaycastParams
	if filter.Version ~= version then
		local list = table.clone(characters)
		for _, extra in filter.Extras do
			if extra.Parent ~= nil then
				table.insert(list, extra)
			end
		end
		filter.Params.FilterDescendantsInstances = list
		filter.Version = version
	end
	return filter.Params
end

return QueryFilter
