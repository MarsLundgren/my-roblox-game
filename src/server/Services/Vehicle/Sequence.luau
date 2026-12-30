--!strict
-- Startup / shutdown sequence progression (pure). The VehicleController asks
-- every tick which stage is active `elapsed` seconds after the sequence began,
-- publishes the stage key as the SequenceStage attribute when it changes, and
-- completes the power transition once the sequence has finished.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local EngineModel = require(Shared.Sim.EngineModel)
local VehicleState = require(Shared.State.VehicleState)

local Sequence = {}

export type Progress = {
	Key: string, -- active stage key ("" before the first stage)
	Label: string,
	Index: number, -- 1-based index of the active stage (0 before the first)
	Changed: boolean, -- Key differs from the previously published key
	Finished: boolean, -- the sequence is complete
}

-- Stages for the sequence a power state runs, or nil if it runs none.
function Sequence.StagesFor(power: VehicleState.PowerState): { EngineModel.Stage }?
	if power == "STARTING" then
		return Config.Engine.StartupStages
	elseif power == "SHUTTING_DOWN" then
		return Config.Engine.ShutdownStages
	end
	return nil
end

function Sequence.Progress(stages: { EngineModel.Stage }, elapsed: number, lastKey: string): Progress
	local stage, index, finished = EngineModel.StageAt(stages, elapsed)
	local key = if stage then stage.Key else ""
	return {
		Key = key,
		Label = if stage then stage.Label else "",
		Index = index,
		Changed = key ~= lastKey,
		Finished = finished,
	}
end

-- Power state reached when the sequence of `power` finishes.
function Sequence.Completion(power: VehicleState.PowerState): VehicleState.PowerState?
	if power == "STARTING" then
		return "OPERATIONAL"
	elseif power == "SHUTTING_DOWN" then
		return "STANDBY"
	end
	return nil
end

-- First stage key of the sequence `power` runs ("" for none), published the
-- moment the power state changes.
function Sequence.InitialKey(power: VehicleState.PowerState): string
	local stages = Sequence.StagesFor(power)
	if stages and stages[1] and stages[1].At <= 0 then
		return stages[1].Key
	end
	return ""
end

return Sequence
