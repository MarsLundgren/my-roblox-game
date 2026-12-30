--!strict
-- Attribute names used on walker models and related instances.
-- The server (VehicleController) is the only writer of walker attributes;
-- clients read them. Keep every name here so systems cannot drift apart.

local Attributes = {}

-- Walker model identity
Attributes.WalkerId = "WalkerId" -- string, unique per deployment
Attributes.Serial = "Serial" -- string, stable per owner
Attributes.Designation = "Designation"
Attributes.Classification = "Classification"
Attributes.ModelClass = "ModelClass"
Attributes.OwnerUserId = "OwnerUserId" -- number
Attributes.PilotUserId = "PilotUserId" -- number, 0 when empty
Attributes.PilotName = "PilotName"
Attributes.PilotDisplayName = "PilotDisplayName"
Attributes.UsingProxyMeshes = "UsingProxyMeshes" -- bool

-- State machine (see State/VehicleState)
Attributes.PowerState = "PowerState" -- STORED/DEPLOYING/STANDBY/STARTING/OPERATIONAL/SHUTTING_DOWN/STOWING/DESTROYED
Attributes.MotionState = "MotionState" -- IDLE/MOVING/CROUCHING/JUMP_PREP/AIRBORNE/LANDING
Attributes.State = "State" -- composite display state (highest priority condition)
Attributes.StateChangedAt = "StateChangedAt" -- workspace:GetServerTimeNow() of last PowerState change
Attributes.MotionChangedAt = "MotionChangedAt"
Attributes.SequenceStage = "SequenceStage" -- current startup/shutdown stage key ("" when none)

-- Engine
Attributes.EngineTemp = "EngineTemp"
Attributes.EnginePower = "EnginePower" -- 0..1 output
Attributes.EngineLoad = "EngineLoad" -- 0..1
Attributes.EngineRestartAt = "EngineRestartAt" -- server time when a restart is allowed again

-- Movement
Attributes.MoveMode = "MoveMode"
Attributes.Crouch = "Crouch" -- bool
Attributes.SpeedLimit = "SpeedLimit" -- studs/s, server computed (mode, damage, overheat, op mode)
Attributes.TurnLimit = "TurnLimit" -- deg/s
Attributes.JumpReadyAt = "JumpReadyAt" -- server time
Attributes.JumpPower = "JumpPower" -- 0..1 multiplier from leg condition
Attributes.Grounded = "Grounded" -- bool (server observation)

-- Weapon
Attributes.Heat = "Heat" -- 0..1
Attributes.Overheated = "Overheated" -- bool
Attributes.WeaponJammedUntil = "WeaponJammedUntil" -- server time
Attributes.AimYaw = "AimYaw" -- radians, gun yaw relative to hull
Attributes.AimPitch = "AimPitch" -- radians, gun pitch relative to hull
Attributes.ShotsFired = "ShotsFired" -- counter for local recoil sync

-- Shield
Attributes.ShieldEnergy = "ShieldEnergy"
Attributes.ShieldMax = "ShieldMax"
Attributes.ShieldActive = "ShieldActive"
Attributes.ShieldCooldownUntil = "ShieldCooldownUntil"
Attributes.ShieldFailed = "ShieldFailed"

-- Components: "HP_" .. ComponentName, "HPMax_" .. ComponentName
Attributes.HealthPrefix = "HP_"
Attributes.HealthMaxPrefix = "HPMax_"
Attributes.Integrity = "Integrity" -- 0..1 overall
Attributes.Emergency = "Emergency" -- bool
Attributes.EmergencyFlags = "EmergencyFlags" -- comma separated codes, see ComponentModel.EmergencyCodes
Attributes.Interference = "Interference" -- 0..1 cockpit display interference

-- Operational mode
Attributes.OpMode = "OpMode"
Attributes.ScanUntil = "ScanUntil" -- server time
Attributes.ScanReadyAt = "ScanReadyAt"
Attributes.Repairing = "Repairing" -- component name being repaired or ""

-- Customization (JSON of the validated selection; parts are recoloured by the server)
Attributes.Customization = "Customization"

-- Tags / attributes on parts inside the walker model
Attributes.PartComponent = "Component" -- on every hittable part: ComponentName
Attributes.PartSegment = "Segment" -- rig segment name
Attributes.PartPaint = "Paint" -- "Primary" | "Secondary" | "Accent" | "Light"

-- Targets (training targets and other tagged objects)
Attributes.TargetName = "TargetName"
Attributes.TargetClass = "TargetClass"
Attributes.TargetHealth = "TargetHealth"
Attributes.TargetMaxHealth = "TargetMaxHealth"
Attributes.TargetId = "TargetId"

-- Maintenance bays
Attributes.BaySupply = "Supply"
Attributes.BayMaxSupply = "MaxSupply"

-- Player attributes
Attributes.PlayerWalkerId = "WalkerId" -- on Player: the id of the player's deployed walker or ""
Attributes.PlayerPiloting = "PilotingWalker" -- on Player: walker id currently piloted or ""

function Attributes.Health(component: string): string
	return Attributes.HealthPrefix .. component
end

function Attributes.HealthMax(component: string): string
	return Attributes.HealthMaxPrefix .. component
end

return Attributes
