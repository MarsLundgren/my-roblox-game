--!strict
-- Engine temperature, power and load simulation plus startup/shutdown stage
-- lookup. Pure; the server advances one instance per walker.

local Config = require(script.Parent.Parent.Config)

local EngineModel = {}

export type State = {
	Temp: number,
	Power: number, -- 0..1 current output
	Load: number, -- 0..1 smoothed demand
	Running: boolean,
	SpinUp: number, -- 0..1 during startup / shutdown
}

export type Inputs = {
	Running: boolean,
	Demand: number, -- 0..1 requested load (movement mode, speed fraction, firing)
	Performance: number, -- 0..1 from engine condition
	HeatMultiplier: number, -- >= 1 from engine damage
	ExtraHeat: number, -- instantaneous degrees added this step (jumps, firing)
}

function EngineModel.new(): State
	return { Temp = Config.Engine.AmbientTemp, Power = 0, Load = 0, Running = false, SpinUp = 0 }
end

function EngineModel.TargetTemp(load: number, heatMultiplier: number): number
	local base = Config.Engine.IdleTemp + (Config.Engine.MaxLoadTemp - Config.Engine.IdleTemp) * math.clamp(load, 0, 1)
	-- Damage pushes the operating temperature up towards the warning band.
	return base + (heatMultiplier - 1) * 18
end

function EngineModel.Step(state: State, inputs: Inputs, dt: number)
	state.Running = inputs.Running
	local spinTarget = if inputs.Running then 1 else 0
	state.SpinUp = state.SpinUp + (spinTarget - state.SpinUp) * (1 - math.exp(-1.6 * dt))
	state.Load = state.Load + (math.clamp(inputs.Demand, 0, 1) - state.Load) * (1 - math.exp(-2.5 * dt))

	local target: number
	local rate: number
	if inputs.Running then
		target = EngineModel.TargetTemp(state.Load, inputs.HeatMultiplier)
		rate = Config.Engine.HeatRate
	else
		target = Config.Engine.AmbientTemp
		rate = Config.Engine.CoolRateOffline
	end
	state.Temp = target + (state.Temp - target) * math.exp(-rate * dt)
	state.Temp += inputs.ExtraHeat

	local derate = if state.Temp >= Config.Engine.OverheatTemp then Config.Engine.OverheatDerate else 1
	state.Power = if inputs.Running then state.SpinUp * math.clamp(inputs.Performance, 0, 1) * derate else state.SpinUp * 0.15
end

function EngineModel.IsWarning(state: State): boolean
	return state.Temp >= Config.Engine.WarningTemp
end

function EngineModel.IsOverheating(state: State): boolean
	return state.Temp >= Config.Engine.OverheatTemp
end

function EngineModel.IsCritical(state: State): boolean
	return state.Temp >= Config.Engine.CriticalTemp
end

-- Speed multiplier the overheat derate imposes.
function EngineModel.SpeedDerate(state: State): number
	return if EngineModel.IsOverheating(state) then Config.Engine.OverheatDerate else 1
end

export type Stage = { Key: string, At: number, Label: string }

-- Returns the stage active `elapsed` seconds into a sequence, its index, and
-- whether the sequence has finished (elapsed past the final stage).
function EngineModel.StageAt(stages: { Stage }, elapsed: number): (Stage?, number, boolean)
	local current: Stage? = nil
	local index = 0
	for i, stage in stages do
		if elapsed >= stage.At then
			current = stage
			index = i
		end
	end
	local last = stages[#stages]
	local finished = last ~= nil and elapsed >= last.At + 0.2
	return current, index, finished
end

function EngineModel.StartupDuration(): number
	local stages = Config.Engine.StartupStages
	return stages[#stages].At + 0.2
end

function EngineModel.ShutdownDuration(): number
	local stages = Config.Engine.ShutdownStages
	return stages[#stages].At + 0.2
end

return EngineModel
