--!strict
-- Energy shield simulation. Pure state + functions; the server owns the live
-- instance per walker and publishes the values as attributes.

local Config = require(script.Parent.Parent.Config)

local ShieldModel = {}

export type State = {
	Energy: number,
	Active: boolean,
	CooldownUntil: number, -- time before which activation is refused (depleted / toggle)
	RegenAfter: number, -- regeneration resumes after this time
	Failed: boolean,
}

export type Modifiers = {
	Capacity: number, -- 0..1 from generator condition
	Recharge: number, -- 0..1
	Failed: boolean,
	Allowed: boolean, -- op mode / power allow the shield
}

function ShieldModel.new(): State
	return {
		Energy = Config.Shield.MaxEnergy,
		Active = false,
		CooldownUntil = 0,
		RegenAfter = 0,
		Failed = false,
	}
end

function ShieldModel.MaxEnergy(mods: Modifiers): number
	return Config.Shield.MaxEnergy * math.clamp(mods.Capacity, 0, 1)
end

-- Returns ok, reason
function ShieldModel.CanActivate(state: State, mods: Modifiers, now: number): (boolean, string?)
	if mods.Failed or state.Failed then
		return false, "SHIELD GENERATOR FAILURE"
	end
	if not mods.Allowed then
		return false, "SHIELD UNAVAILABLE"
	end
	if now < state.CooldownUntil then
		return false, "SHIELD RECHARGING"
	end
	if state.Energy < Config.Shield.MinActivateEnergy then
		return false, "INSUFFICIENT SHIELD ENERGY"
	end
	return true, nil
end

function ShieldModel.SetActive(state: State, mods: Modifiers, active: boolean, now: number): (boolean, string?)
	if active == state.Active then
		return true, nil
	end
	if active then
		local ok, reason = ShieldModel.CanActivate(state, mods, now)
		if not ok then
			return false, reason
		end
		state.Active = true
	else
		state.Active = false
		state.RegenAfter = now + Config.Shield.RegenDelay
	end
	state.CooldownUntil = math.max(state.CooldownUntil, now + Config.Shield.ToggleCooldown)
	return true, nil
end

-- Advances the simulation. Returns an event string when something notable
-- happened ("Depleted" | "Failed" | "Flicker"), else nil.
function ShieldModel.Step(state: State, mods: Modifiers, dt: number, now: number, random: (() -> number)?): string?
	local maxEnergy = ShieldModel.MaxEnergy(mods)
	if mods.Failed then
		local wasActive = state.Active
		state.Failed = true
		state.Active = false
		state.Energy = 0
		return if wasActive then "Failed" else nil
	end
	state.Failed = false
	if state.Active and not mods.Allowed then
		state.Active = false
		state.RegenAfter = now + Config.Shield.RegenDelay
	end
	if state.Active then
		state.Energy -= Config.Shield.DrainPerSecond * dt
		if state.Energy <= 0 then
			state.Energy = 0
			state.Active = false
			state.CooldownUntil = now + Config.Shield.DepletedCooldown / math.max(mods.Recharge, 0.25)
			state.RegenAfter = state.CooldownUntil
			return "Depleted"
		end
		if mods.Capacity < 1 then
			local rng = random or math.random
			-- Damaged generators flicker off occasionally.
			local flickerChance = Config.Shield.FlickerChancePerSecond * dt
			if mods.Capacity < 0.3 + 0.7 * Config.Shield.FlickerCondition and rng() < flickerChance then
				state.Active = false
				state.RegenAfter = now + Config.Shield.RegenDelay
				state.CooldownUntil = now + Config.Shield.ToggleCooldown * 3
				return "Flicker"
			end
		end
	elseif now >= state.RegenAfter then
		state.Energy = math.min(maxEnergy, state.Energy + Config.Shield.RegenPerSecond * mods.Recharge * dt)
	end
	state.Energy = math.min(state.Energy, maxEnergy)
	return nil
end

-- Absorbs incoming damage. Returns (damagePassedThrough, absorbed, depleted).
function ShieldModel.Absorb(state: State, mods: Modifiers, damage: number, now: number): (number, number, boolean)
	if not state.Active or damage <= 0 then
		return damage, 0, false
	end
	local capacity = state.Energy / Config.Shield.AbsorbEfficiency
	local absorbed = math.min(capacity, damage)
	state.Energy -= absorbed * Config.Shield.AbsorbEfficiency
	state.RegenAfter = now + Config.Shield.RegenDelay
	local depleted = false
	if state.Energy <= 0.001 then
		state.Energy = 0
		state.Active = false
		state.CooldownUntil = now + Config.Shield.DepletedCooldown / math.max(mods.Recharge, 0.25)
		state.RegenAfter = state.CooldownUntil
		depleted = true
	end
	return damage - absorbed, absorbed, depleted
end

return ShieldModel
