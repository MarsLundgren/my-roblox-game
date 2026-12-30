--!strict
-- The set of deployed walkers on this server. Lookup only; it never changes
-- walker state itself.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Signal = require(Shared.Util.Signal)
local WalkerQuery = require(Shared.Util.WalkerQuery)
local Types = require(script.Parent.Types)

type WalkerRecord = Types.WalkerRecord

local WalkerRegistry = {}

WalkerRegistry.Added = Signal.new() -- (record)
WalkerRegistry.Removed = Signal.new() -- (record)

local byId: { [string]: WalkerRecord } = {}
local byModel: { [Model]: WalkerRecord } = {}

function WalkerRegistry.Add(record: WalkerRecord)
	assert(byId[record.Id] == nil, "duplicate walker id " .. record.Id)
	byId[record.Id] = record
	byModel[record.Model] = record
	WalkerRegistry.Added:Fire(record)
end

function WalkerRegistry.Remove(record: WalkerRecord)
	if byId[record.Id] ~= record then
		return
	end
	byId[record.Id] = nil
	byModel[record.Model] = nil
	WalkerRegistry.Removed:Fire(record)
end

function WalkerRegistry.Get(id: any): WalkerRecord?
	if type(id) ~= "string" then
		return nil
	end
	return byId[id]
end

function WalkerRegistry.FromModel(model: Model?): WalkerRecord?
	if not model then
		return nil
	end
	return byModel[model]
end

-- The walker containing `part` (for hit detection), if any.
function WalkerRegistry.FromPart(part: Instance?): WalkerRecord?
	return WalkerRegistry.FromModel(WalkerQuery.FromPart(part))
end

function WalkerRegistry.ByOwner(userId: number): WalkerRecord?
	for _, record in byId do
		if record.OwnerUserId == userId then
			return record
		end
	end
	return nil
end

function WalkerRegistry.ByPilot(player: Player): WalkerRecord?
	for _, record in byId do
		if record.Pilot == player then
			return record
		end
	end
	return nil
end

function WalkerRegistry.All(): { WalkerRecord }
	local out = {}
	for _, record in byId do
		table.insert(out, record)
	end
	return out
end

function WalkerRegistry.Count(): number
	local n = 0
	for _ in byId do
		n += 1
	end
	return n
end

return WalkerRegistry
