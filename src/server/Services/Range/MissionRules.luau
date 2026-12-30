--!strict
-- Pure rules for operational modes, sensor scans and maintenance repairs. The
-- Mission and Combat services gather the live facts (state, positions, permissions)
-- and ask these functions for a decision, so every refusal reason and every repair
-- calculation is unit tested and identical wherever it is used.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local VehicleState = require(Shared.State.VehicleState)

local MissionRules = {}

export type ModeRules = {
	Weapons: boolean,
	Shield: boolean,
	Scan: boolean,
	Movement: boolean,
	DamageEnabled: boolean,
	SpeedMultiplier: number,
}

-- Horizontal root speed (studs/s) below which the walker counts as stationary.
MissionRules.StationarySpeed = 1.5
-- Vertical distance (studs) between a walker root and a bay origin that still counts as
-- "in the bay" (the root rides ~StandHeight above the bay floor).
MissionRules.BayVerticalReach = 40

-- The Config.OpModes entry for a mode name, or nil for anything that is not an op mode.
function MissionRules.ModeRules(mode: any): ModeRules?
	if type(mode) ~= "string" or table.find(Config.OpModes.Order, mode :: any) == nil then
		return nil
	end
	local rules = (Config.OpModes :: any)[mode]
	if type(rules) ~= "table" then
		return nil
	end
	return rules :: ModeRules
end

function MissionRules.IsMode(mode: any): boolean
	return MissionRules.ModeRules(mode) ~= nil
end

local function seconds(value: number): string
	return string.format("%.1fS", math.max(0, value))
end

------------------------------------------------------------------------------
-- Operational mode switching
------------------------------------------------------------------------------

export type SwitchInput = {
	Current: string,
	Target: string,
	Authorised: boolean, -- pilot or owner
	Power: VehicleState.PowerState,
	Motion: VehicleState.MotionState,
	Speed: number, -- horizontal root speed
	Now: number,
	ChangedAt: number, -- record.OpModeChangedAt
}

-- Returns ok, reason. `ok` with Current == Target means "nothing to do".
function MissionRules.CanSwitchMode(input: SwitchInput): (boolean, string?)
	if not MissionRules.IsMode(input.Target) then
		return false, "INVALID MODE"
	end
	if not input.Authorised then
		return false, "NOT AUTHORISED"
	end
	local power = input.Power
	if power == "STORED" or power == "STOWING" or power == "DESTROYED" then
		return false, "WALKER NOT AVAILABLE"
	end
	if input.Current == input.Target then
		return true, nil
	end
	local wait = Config.OpModes.SwitchCooldown - (input.Now - input.ChangedAt)
	if wait > 0 then
		return false, "MODE SWITCH COOLDOWN " .. seconds(wait)
	end
	if power == "OPERATIONAL" and (VehicleState.IsAirborne(input.Motion) or input.Motion == "LANDING") then
		return false, "CANNOT SWITCH MODE WHILE AIRBORNE"
	end
	if input.Target == "Maintenance" and (input.Motion == "MOVING" or input.Speed > MissionRules.StationarySpeed) then
		return false, "STOP THE WALKER TO ENTER MAINTENANCE"
	end
	return true, nil
end

-- One-line summary of what a mode enables, built from Config (shown in notices).
function MissionRules.Describe(mode: string): string
	local rules = MissionRules.ModeRules(mode)
	if not rules then
		return ""
	end
	local parts = {
		if rules.Weapons then "WEAPONS ARMED" else "WEAPONS SAFE",
		if rules.Shield then "SHIELD AVAILABLE" else "SHIELD OFFLINE",
	}
	if rules.Scan then
		table.insert(parts, "SCAN AVAILABLE")
	end
	if not rules.Movement then
		table.insert(parts, "MOVEMENT LOCKED")
	end
	if not rules.DamageEnabled then
		table.insert(parts, "LIVE DAMAGE DISABLED")
	end
	return table.concat(parts, " / ")
end

------------------------------------------------------------------------------
-- Sensor scan
------------------------------------------------------------------------------

export type ScanInput = {
	IsPilot: boolean,
	OpMode: string,
	Power: VehicleState.PowerState,
	SensorsOnline: boolean,
	Now: number,
	ReadyAt: number,
}

function MissionRules.CanScan(input: ScanInput): (boolean, string?)
	if not input.IsPilot then
		return false, "NOT THE PILOT"
	end
	local rules = MissionRules.ModeRules(input.OpMode)
	if not rules or not rules.Scan then
		return false, "SCAN UNAVAILABLE IN " .. string.upper(input.OpMode) .. " MODE"
	end
	if input.Power ~= "OPERATIONAL" then
		return false, "ENGINE NOT RUNNING"
	end
	if not input.SensorsOnline then
		return false, "SENSORS OFFLINE"
	end
	if input.Now < input.ReadyAt then
		return false, "SCAN RECHARGING " .. seconds(input.ReadyAt - input.Now)
	end
	return true, nil
end

------------------------------------------------------------------------------
-- Maintenance repairs
------------------------------------------------------------------------------

export type RepairInput = {
	Authorised: boolean, -- owner, pilot or admin
	OpMode: string,
	Power: VehicleState.PowerState,
	Component: string,
	Health: number,
	MaxHealth: number,
	InBay: boolean,
	Supply: number, -- supply of the best bay in range
}

function MissionRules.CanRepair(input: RepairInput): (boolean, string?)
	if not input.Authorised then
		return false, "NOT AUTHORISED"
	end
	if input.MaxHealth <= 0 then
		return false, "INVALID COMPONENT"
	end
	if input.OpMode ~= "Maintenance" then
		return false, "MAINTENANCE MODE REQUIRED"
	end
	if input.Power == "DESTROYED" then
		return false, "WALKER DESTROYED"
	end
	if input.Power ~= "STANDBY" and input.Power ~= "OPERATIONAL" then
		return false, "WALKER NOT READY"
	end
	if input.Health >= input.MaxHealth then
		return false, "COMPONENT AT FULL CONDITION"
	end
	if input.Component == "Engine" and input.Power ~= "STANDBY" then
		return false, "SHUT DOWN THE ENGINE FOR ENGINE REPAIRS"
	end
	if not input.InBay then
		return false, "NOT IN A MAINTENANCE BAY"
	end
	if input.Supply <= 0 then
		return false, "BAY SUPPLY EXHAUSTED"
	end
	return true, nil
end

-- Health restored and supply consumed by one repair step.
function MissionRules.RepairStep(
	health: number,
	maxHealth: number,
	supply: number,
	rate: number,
	supplyPerHealth: number,
	dt: number
): (number, number)
	if health >= maxHealth or supply <= 0 or dt <= 0 or rate <= 0 then
		return 0, 0
	end
	local wanted = math.min(rate * dt, maxHealth - health)
	local affordable = if supplyPerHealth > 0 then supply / supplyPerHealth else math.huge
	local added = math.max(0, math.min(wanted, affordable))
	return added, added * math.max(0, supplyPerHealth)
end

-- Supply after idle regeneration.
function MissionRules.Regen(supply: number, maxSupply: number, regenPerSecond: number, dt: number): number
	return math.clamp(supply + regenPerSecond * math.max(0, dt), 0, maxSupply)
end

-- Seconds and supply needed to restore `missing` health at the configured rates.
function MissionRules.RepairEstimate(missing: number): (number, number)
	local m = Config.Maintenance
	local amount = math.max(0, missing)
	return amount / m.RepairRate, amount * m.SupplyPerHealth
end

-- Whether a walker root at `rootPosition` is inside a bay centred at `bayPosition`.
-- Horizontal distance decides; the vertical reach only rejects bays on other levels.
function MissionRules.InBay(rootPosition: Vector3, bayPosition: Vector3, radius: number): boolean
	local flat = Vector3.new(rootPosition.X - bayPosition.X, 0, rootPosition.Z - bayPosition.Z)
	return flat.Magnitude <= radius and math.abs(rootPosition.Y - bayPosition.Y) <= MissionRules.BayVerticalReach
end

return MissionRules
