--!strict
-- Component health model and the functional consequences of damage.
-- Pure: operates on a plain table of health values so the server, the client
-- UI and the unit tests all derive identical effects.

local Config = require(script.Parent.Parent.Config)

local ComponentModel = {}

local MAX_HEALTH = Config.Components.MaxHealth :: { [string]: number }
local WEIGHT = Config.Components.Weight :: { [string]: number }

export type ComponentName = Config.ComponentName
export type Health = { [string]: number }
export type Status = "NOMINAL" | "DAMAGED" | "CRITICAL" | "OFFLINE"

export type Effects = {
	SpeedMultiplier: number, -- applied to movement speed
	TurnMultiplier: number,
	StepAsymmetry: number, -- -1..1, negative favours left leg (left weaker -> shorter left steps)
	JumpPower: number, -- 0..1 multiplier
	JumpAvailable: boolean,
	EnginePerformance: number, -- 0..1
	EngineHeatMultiplier: number,
	EngineFailed: boolean,
	WeaponOnline: boolean,
	WeaponHeatMultiplier: number,
	WeaponMalfunctionChance: number, -- per shot
	Interference: number, -- 0..1 cockpit display interference
	TargetingOnline: boolean,
	LockTimeMultiplier: number,
	ShieldCapacity: number, -- 0..1 multiplier on max energy
	ShieldRecharge: number, -- 0..1 multiplier on regen
	ShieldFailed: boolean,
	ShieldFlicker: boolean,
	Integrity: number, -- 0..1 weighted overall
	Emergency: boolean,
	Destroyed: boolean,
}

ComponentModel.EmergencyCodes = {
	ENGINE_FAILURE = "ENGINE FAILURE",
	ENGINE_CRITICAL = "ENGINE CRITICAL",
	LEFT_LEG_DAMAGED = "LEFT LEG DAMAGED",
	RIGHT_LEG_DAMAGED = "RIGHT LEG DAMAGED",
	LEFT_LEG_FAILURE = "LEFT LEG FAILURE",
	RIGHT_LEG_FAILURE = "RIGHT LEG FAILURE",
	WEAPON_OFFLINE = "WEAPON SYSTEM OFFLINE",
	WEAPON_DAMAGED = "WEAPON SYSTEM DAMAGED",
	SHIELD_FAILURE = "SHIELD GENERATOR FAILURE",
	SHIELD_DAMAGED = "SHIELD GENERATOR DAMAGED",
	COCKPIT_DAMAGED = "COCKPIT DAMAGED",
	COCKPIT_FAILURE = "COCKPIT SYSTEMS FAILURE",
	CRITICAL_DAMAGE = "CRITICAL VEHICLE DAMAGE",
	OVERHEAT = "ENGINE OVERHEATING",
}

function ComponentModel.Full(): Health
	local h = {}
	for name, max in MAX_HEALTH do
		h[name] = max
	end
	return h
end

function ComponentModel.Fraction(health: Health, component: string): number
	local max = MAX_HEALTH[component]
	if not max or max <= 0 then
		return 0
	end
	return math.clamp((health[component] or 0) / max, 0, 1)
end

function ComponentModel.Status(fraction: number): Status
	if fraction <= 0 then
		return "OFFLINE"
	elseif fraction < Config.Components.CriticalThreshold then
		return "CRITICAL"
	elseif fraction < Config.Components.DamagedThreshold then
		return "DAMAGED"
	end
	return "NOMINAL"
end

function ComponentModel.Integrity(health: Health): number
	local total, weightSum = 0, 0
	for name, weight in WEIGHT do
		total += ComponentModel.Fraction(health, name) * weight
		weightSum += weight
	end
	return if weightSum > 0 then total / weightSum else 0
end

-- Applies damage to one component (plus structural spill to Body). Returns the
-- amount actually removed from each component.
function ComponentModel.ApplyDamage(health: Health, component: string, amount: number): { [string]: number }
	local applied: { [string]: number } = {}
	if amount <= 0 or MAX_HEALTH[component] == nil then
		return applied
	end
	local function hit(name: string, value: number)
		local before = health[name] or 0
		local after = math.max(0, before - value)
		health[name] = after
		if before - after > 0 then
			applied[name] = (applied[name] or 0) + (before - after)
		end
	end
	hit(component, amount)
	if component ~= "Body" then
		hit("Body", amount * Config.Components.StructuralSpill)
	end
	return applied
end

function ComponentModel.Repair(health: Health, component: string, amount: number): number
	local max = MAX_HEALTH[component]
	if not max or amount <= 0 then
		return 0
	end
	local before = health[component] or 0
	local after = math.min(max, before + amount)
	health[component] = after
	return after - before
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

function ComponentModel.Effects(health: Health): Effects
	local left = ComponentModel.Fraction(health, "LeftLeg")
	local right = ComponentModel.Fraction(health, "RightLeg")
	local engine = ComponentModel.Fraction(health, "Engine")
	local weapon = ComponentModel.Fraction(health, "Weapon")
	local cockpit = ComponentModel.Fraction(health, "Cockpit")
	local shield = ComponentModel.Fraction(health, "ShieldGenerator")
	local body = ComponentModel.Fraction(health, "Body")
	local integrity = ComponentModel.Integrity(health)

	local legAvg = (left + right) / 2
	local legMin = math.min(left, right)
	-- A failed leg still drags along at a limp.
	local speed = lerp(0.3, 1, legAvg) * (if legMin <= 0 then 0.6 else 1)
	local engineFailed = engine <= 0
	local enginePerf = if engineFailed then 0 else lerp(0.45, 1, engine)

	local critical = false
	for name in MAX_HEALTH do
		if ComponentModel.Fraction(health, name) < Config.Components.CriticalThreshold then
			critical = true
			break
		end
	end

	local interference = 0
	if cockpit < 0.6 then
		interference = lerp(0.75, 0.15, math.clamp(cockpit / 0.6, 0, 1))
	end
	if cockpit <= 0 then
		interference = 1
	end

	return {
		SpeedMultiplier = speed * lerp(0.7, 1, enginePerf),
		TurnMultiplier = lerp(0.55, 1, legAvg),
		StepAsymmetry = math.clamp(left - right, -1, 1),
		JumpPower = lerp(0.4, 1, legMin) * lerp(0.7, 1, enginePerf),
		JumpAvailable = legMin >= Config.Jump.MinLegCondition and not engineFailed,
		EnginePerformance = enginePerf,
		EngineHeatMultiplier = 1 + (1 - engine) * 1.5,
		EngineFailed = engineFailed,
		WeaponOnline = weapon > 0,
		WeaponHeatMultiplier = if weapon < 0.5 then Config.Weapon.DamagedHeatMultiplier else 1,
		WeaponMalfunctionChance = if weapon > 0 and weapon < Config.Weapon.MalfunctionCondition
			then Config.Weapon.MalfunctionChance * (1 + (Config.Weapon.MalfunctionCondition - weapon) * 4)
			else 0,
		Interference = interference,
		TargetingOnline = cockpit > 0,
		LockTimeMultiplier = if cockpit < Config.Components.CriticalThreshold then Config.Targeting.CockpitDamageLockMultiplier else 1,
		ShieldCapacity = if shield <= 0 then 0 else lerp(0.3, 1, shield),
		ShieldRecharge = if shield <= 0 then 0 else lerp(0.4, 1, shield),
		ShieldFailed = shield <= 0,
		ShieldFlicker = shield > 0 and shield < Config.Shield.FlickerCondition,
		Integrity = integrity,
		Emergency = critical or integrity < Config.Components.EmergencyIntegrity,
		Destroyed = body <= 0 or integrity < Config.Components.DestroyIntegrity,
	}
end

-- Emergency codes that are actually true for this health table (never reports
-- systems that are functioning normally).
function ComponentModel.EmergencyFlags(health: Health, overheating: boolean): { string }
	local flags = {}
	local function frac(n: string): number
		return ComponentModel.Fraction(health, n)
	end
	local crit = Config.Components.CriticalThreshold
	local dmg = Config.Components.DamagedThreshold

	if frac("Engine") <= 0 then
		table.insert(flags, "ENGINE_FAILURE")
	elseif frac("Engine") < crit then
		table.insert(flags, "ENGINE_CRITICAL")
	end
	if overheating then
		table.insert(flags, "OVERHEAT")
	end
	for _, side in { "Left", "Right" } do
		local f = frac(side .. "Leg")
		local upper = string.upper(side)
		if f <= 0 then
			table.insert(flags, upper .. "_LEG_FAILURE")
		elseif f < crit then
			table.insert(flags, upper .. "_LEG_DAMAGED")
		end
	end
	if frac("Weapon") <= 0 then
		table.insert(flags, "WEAPON_OFFLINE")
	elseif frac("Weapon") < crit then
		table.insert(flags, "WEAPON_DAMAGED")
	end
	if frac("ShieldGenerator") <= 0 then
		table.insert(flags, "SHIELD_FAILURE")
	elseif frac("ShieldGenerator") < crit then
		table.insert(flags, "SHIELD_DAMAGED")
	end
	if frac("Cockpit") <= 0 then
		table.insert(flags, "COCKPIT_FAILURE")
	elseif frac("Cockpit") < crit then
		table.insert(flags, "COCKPIT_DAMAGED")
	end
	if ComponentModel.Integrity(health) < Config.Components.EmergencyIntegrity or frac("Body") < crit then
		table.insert(flags, "CRITICAL_DAMAGE")
	end
	local _ = dmg
	return flags
end

function ComponentModel.FlagText(code: string): string
	return (ComponentModel.EmergencyCodes :: any)[code] or code
end

return ComponentModel
