--!strict
-- Weapon heat with overheat lockout (preserves the original overheating
-- behaviour: firing adds heat, heat cools over time, overheating locks the
-- weapon until it cools below the recovery level).

local Config = require(script.Parent.Parent.Config)

local HeatModel = {}

export type State = { Heat: number, Overheated: boolean }

function HeatModel.new(): State
	return { Heat = 0, Overheated = false }
end

function HeatModel.CanFire(state: State): boolean
	return not state.Overheated and state.Heat < Config.Weapon.OverheatThreshold
end

-- Adds the heat of one shot. Returns true if this shot caused an overheat.
function HeatModel.AddShot(state: State, multiplier: number?): boolean
	state.Heat = math.min(Config.Weapon.OverheatThreshold, state.Heat + Config.Weapon.HeatPerShot * (multiplier or 1))
	if state.Heat >= Config.Weapon.OverheatThreshold - 1e-6 and not state.Overheated then
		state.Overheated = true
		return true
	end
	return false
end

-- Cools the weapon. Returns true when an overheat lockout just ended.
function HeatModel.Step(state: State, dt: number): boolean
	state.Heat = math.max(0, state.Heat - Config.Weapon.CoolRate * dt)
	if state.Overheated and state.Heat <= Config.Weapon.OverheatRecover then
		state.Overheated = false
		return true
	end
	return false
end

return HeatModel
