--!strict
-- Read-only helpers for walker models. Clients (and server code that only
-- needs to read) use these instead of touching attribute names directly.

local Workspace = game:GetService("Workspace")

local Attributes = require(script.Parent.Parent.Attributes)
local Config = require(script.Parent.Parent.Config)
local VehicleState = require(script.Parent.Parent.State.VehicleState)

local WalkerQuery = {}

export type Snapshot = {
	Model: Model,
	Id: string,
	Serial: string,
	Designation: string,
	Classification: string,
	ModelClass: string,
	OwnerUserId: number,
	PilotUserId: number,
	PilotName: string,
	PilotDisplayName: string,
	Power: VehicleState.PowerState,
	Motion: VehicleState.MotionState,
	State: string,
	StateChangedAt: number,
	SequenceStage: string,
	EngineTemp: number,
	EnginePower: number,
	EngineLoad: number,
	EngineRestartAt: number,
	MoveMode: string,
	Crouch: boolean,
	SpeedLimit: number,
	TurnLimit: number,
	JumpReadyAt: number,
	JumpPower: number,
	Heat: number,
	Overheated: boolean,
	WeaponJammedUntil: number,
	AimYaw: number,
	AimPitch: number,
	ShieldEnergy: number,
	ShieldMax: number,
	ShieldActive: boolean,
	ShieldCooldownUntil: number,
	ShieldFailed: boolean,
	Health: { [string]: number },
	HealthMax: { [string]: number },
	Integrity: number,
	Emergency: boolean,
	EmergencyFlags: { string },
	Interference: number,
	OpMode: string,
	ScanUntil: number,
	ScanReadyAt: number,
	Repairing: string,
	UsingProxyMeshes: boolean,
}

local function num(model: Instance, name: string, default: number): number
	local v = model:GetAttribute(name)
	return if type(v) == "number" then v else default
end

local function str(model: Instance, name: string, default: string): string
	local v = model:GetAttribute(name)
	return if type(v) == "string" then v else default
end

local function bool(model: Instance, name: string): boolean
	return model:GetAttribute(name) == true
end

function WalkerQuery.Folder(): Folder?
	return Workspace:FindFirstChild(Config.Deployment.WalkerFolderName) :: Folder?
end

-- True if `inst` is a walker model (has a WalkerId attribute).
function WalkerQuery.IsWalker(inst: Instance?): boolean
	return inst ~= nil and inst:IsA("Model") and type(inst:GetAttribute(Attributes.WalkerId)) == "string"
end

-- Finds the walker model that contains `part`, if any.
function WalkerQuery.FromPart(part: Instance?): Model?
	local current = part
	while current and current ~= Workspace do
		if WalkerQuery.IsWalker(current) then
			return current :: Model
		end
		current = current.Parent
	end
	return nil
end

function WalkerQuery.All(): { Model }
	local out = {}
	local folder = WalkerQuery.Folder()
	if folder then
		for _, child in folder:GetChildren() do
			if WalkerQuery.IsWalker(child) then
				table.insert(out, child :: Model)
			end
		end
	end
	return out
end

function WalkerQuery.ById(id: string): Model?
	for _, model in WalkerQuery.All() do
		if model:GetAttribute(Attributes.WalkerId) == id then
			return model
		end
	end
	return nil
end

function WalkerQuery.PilotedBy(userId: number): Model?
	for _, model in WalkerQuery.All() do
		if model:GetAttribute(Attributes.PilotUserId) == userId then
			return model
		end
	end
	return nil
end

function WalkerQuery.OwnedBy(userId: number): Model?
	for _, model in WalkerQuery.All() do
		if model:GetAttribute(Attributes.OwnerUserId) == userId then
			return model
		end
	end
	return nil
end

function WalkerQuery.Power(model: Model): VehicleState.PowerState
	local v = model:GetAttribute(Attributes.PowerState)
	if VehicleState.IsPowerState(v) then
		return v :: VehicleState.PowerState
	end
	return "STORED"
end

function WalkerQuery.Motion(model: Model): VehicleState.MotionState
	local v = model:GetAttribute(Attributes.MotionState)
	if VehicleState.IsMotionState(v) then
		return v :: VehicleState.MotionState
	end
	return "IDLE"
end

function WalkerQuery.HealthFraction(model: Model, component: string): number
	local hp = num(model, Attributes.Health(component), 0)
	local max = num(model, Attributes.HealthMax(component), 0)
	if max <= 0 then
		return 0
	end
	return math.clamp(hp / max, 0, 1)
end

function WalkerQuery.Snapshot(model: Model): Snapshot
	local health: { [string]: number } = {}
	local healthMax: { [string]: number } = {}
	for _, component in Config.Components.Order do
		health[component] = num(model, Attributes.Health(component), 0)
		healthMax[component] = num(model, Attributes.HealthMax(component), (Config.Components.MaxHealth :: any)[component] or 0)
	end
	local flagsText = str(model, Attributes.EmergencyFlags, "")
	local flags = if flagsText == "" then {} else string.split(flagsText, ",")
	return {
		Model = model,
		Id = str(model, Attributes.WalkerId, ""),
		Serial = str(model, Attributes.Serial, ""),
		Designation = str(model, Attributes.Designation, Config.Identity.DefaultDesignation),
		Classification = str(model, Attributes.Classification, Config.Identity.DefaultClassification),
		ModelClass = str(model, Attributes.ModelClass, Config.Identity.ModelClass),
		OwnerUserId = num(model, Attributes.OwnerUserId, 0),
		PilotUserId = num(model, Attributes.PilotUserId, 0),
		PilotName = str(model, Attributes.PilotName, ""),
		PilotDisplayName = str(model, Attributes.PilotDisplayName, ""),
		Power = WalkerQuery.Power(model),
		Motion = WalkerQuery.Motion(model),
		State = str(model, Attributes.State, "STORED"),
		StateChangedAt = num(model, Attributes.StateChangedAt, 0),
		SequenceStage = str(model, Attributes.SequenceStage, ""),
		EngineTemp = num(model, Attributes.EngineTemp, Config.Engine.AmbientTemp),
		EnginePower = num(model, Attributes.EnginePower, 0),
		EngineLoad = num(model, Attributes.EngineLoad, 0),
		EngineRestartAt = num(model, Attributes.EngineRestartAt, 0),
		MoveMode = str(model, Attributes.MoveMode, Config.Movement.DefaultMode),
		Crouch = bool(model, Attributes.Crouch),
		SpeedLimit = num(model, Attributes.SpeedLimit, 0),
		TurnLimit = num(model, Attributes.TurnLimit, 0),
		JumpReadyAt = num(model, Attributes.JumpReadyAt, 0),
		JumpPower = num(model, Attributes.JumpPower, 1),
		Heat = num(model, Attributes.Heat, 0),
		Overheated = bool(model, Attributes.Overheated),
		WeaponJammedUntil = num(model, Attributes.WeaponJammedUntil, 0),
		AimYaw = num(model, Attributes.AimYaw, 0),
		AimPitch = num(model, Attributes.AimPitch, 0),
		ShieldEnergy = num(model, Attributes.ShieldEnergy, 0),
		ShieldMax = num(model, Attributes.ShieldMax, Config.Shield.MaxEnergy),
		ShieldActive = bool(model, Attributes.ShieldActive),
		ShieldCooldownUntil = num(model, Attributes.ShieldCooldownUntil, 0),
		ShieldFailed = bool(model, Attributes.ShieldFailed),
		Health = health,
		HealthMax = healthMax,
		Integrity = num(model, Attributes.Integrity, 1),
		Emergency = bool(model, Attributes.Emergency),
		EmergencyFlags = flags,
		Interference = num(model, Attributes.Interference, 0),
		OpMode = str(model, Attributes.OpMode, Config.OpModes.Default),
		ScanUntil = num(model, Attributes.ScanUntil, 0),
		ScanReadyAt = num(model, Attributes.ScanReadyAt, 0),
		Repairing = str(model, Attributes.Repairing, ""),
		UsingProxyMeshes = bool(model, Attributes.UsingProxyMeshes),
	}
end

-- Server-synchronised clock (same timeline as the *At / *Until attributes).
function WalkerQuery.Now(): number
	return Workspace:GetServerTimeNow()
end

return WalkerQuery
