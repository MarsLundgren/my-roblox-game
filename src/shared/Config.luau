--!strict
-- Central tuning for the walker simulator. Every gameplay number lives here so
-- systems never hard-code values. Units: studs, seconds, degrees unless noted.
-- Server-side rules read these values; clients only use them for prediction,
-- animation and UI, so editing them on a client cannot change gameplay.

local Config = {}

Config.Version = "2.0.0"

------------------------------------------------------------------------------
-- Identity
------------------------------------------------------------------------------
Config.Identity = {
	DefaultDesignation = "RW-7",
	DefaultClassification = "LIGHT RECONNAISSANCE",
	ModelClass = "BIPEDAL RECON WALKER",
	SerialPrefix = "WR",
	MaxDesignationLength = 24,
	MaxClassificationLength = 32,
}

------------------------------------------------------------------------------
-- Administration
------------------------------------------------------------------------------
Config.Admin = {
	-- Extra administrators by UserId. The experience owner (user or group
	-- owner) is always an administrator.
	UserIds = {} :: { number },
	-- Optional group rank gate: members of GroupId with rank >= MinRank.
	GroupId = 0,
	MinRank = 254,
}

------------------------------------------------------------------------------
-- Rig / assembly
------------------------------------------------------------------------------
Config.Rig = {
	-- Name of the imported mesh model inside ReplicatedStorage.WalkerAssets
	-- (replicated so clients can build customization previews from the same meshes).
	MeshModelName = "WalkerMeshes",
	-- Uniform scale applied on top of the manifest (manifest is 1 stud per source unit).
	Scale = 1,
	-- Extra rotation applied inside every imported MeshPart. Leave identity unless
	-- the importer rotated the meshes (see docs/INSTALL.md, "Orientation check").
	ImportRotation = CFrame.identity,
	-- Roblox asset id of the uploaded walker model (tools/rig/upload_model.py).
	-- When ReplicatedStorage.WalkerAssets has no imported model, the server
	-- loads this asset at start. 0 = not uploaded (proxy parts are used).
	MeshAssetId = 121775575756121,
	-- Tolerance (fraction) when comparing imported MeshPart sizes to the manifest.
	SizeTolerance = 0.08,
	-- Physics root collider, in model space (origin on the ground under the hips).
	RootSize = Vector3.new(4.6, 5.2, 8.6),
	RootOffset = Vector3.new(0, 12.4, 0.6),
	RootDensity = 2.2,
	-- Height of the root centre above the ground when standing.
	StandHeight = 12.4,
	CrouchDrop = 2.6,
	-- Seat placement relative to the manifest's SeatSurface anchor.
	SeatOffset = Vector3.new(0, 0.15, 0),
	SeatSize = Vector3.new(1.8, 0.3, 1.6),
	-- Gun mechanical limits relative to the hull.
	GunYawLimit = 28,
	GunPitchUp = 18,
	GunPitchDown = 22,
	GunTurnSpeed = 140, -- degrees per second
}

------------------------------------------------------------------------------
-- Movement
------------------------------------------------------------------------------
export type MoveMode = "Walk" | "Standard" | "Fast"

Config.Movement = {
	Modes = {
		-- StepDuration is the slowest swing; the gait planner shortens swings at speed so the
		-- body never outruns one stride per step. HipDrop lowers the hull while moving at full
		-- mode speed (blend with speed fraction): a lower stance gives the digitigrade legs the
		-- reach a longer stride needs (tuned with the gait simulation in tests/gait.spec.luau).
		Walk = { Speed = 7, TurnRate = 70, StepLength = 3.4, StepHeight = 1.0, StepDuration = 0.62, BodyBob = 0.18, EngineLoad = 0.25, HipDrop = 0.2 },
		Standard = { Speed = 13, TurnRate = 85, StepLength = 4.6, StepHeight = 1.4, StepDuration = 0.46, BodyBob = 0.28, EngineLoad = 0.5, HipDrop = 0.6 },
		Fast = { Speed = 21, TurnRate = 95, StepLength = 5.6, StepHeight = 1.9, StepDuration = 0.34, BodyBob = 0.42, EngineLoad = 0.85, HipDrop = 1.2 },
	},
	ModeOrder = { "Walk", "Standard", "Fast" } :: { MoveMode },
	DefaultMode = "Standard" :: MoveMode,
	CrouchSpeedMultiplier = 0.45,
	ReverseSpeedMultiplier = 0.55,
	Acceleration = 16, -- studs/s^2
	Deceleration = 22,
	ModeBlendTime = 0.6, -- seconds to blend gait parameters between modes
	HoverStiffness = 9, -- vertical correction gain (1/s)
	MaxClimbSpeed = 14,
	MaxDropSpeed = 30,
	GroundProbeLength = 40,
	MaxStepUp = 2.4, -- tallest ledge the gait will climb without a jump
	MaxSlopeAngle = 38,
	ReconSpeedMultiplier = 1.15,
}

------------------------------------------------------------------------------
-- Jumping
------------------------------------------------------------------------------
Config.Jump = {
	PrepTime = 0.38,
	LaunchVelocity = 46,
	ForwardBoost = 6,
	Cooldown = 2.2,
	LandingTime = 0.45,
	MinLegCondition = 0.15, -- either leg below this fraction: jump unavailable
	AirborneHeightMargin = 1.2, -- root height above stand height that counts as airborne
	MaxAirTime = 6, -- server safety net
	EngineHeat = 6, -- engine temperature added per jump
}

------------------------------------------------------------------------------
-- Engine and power
------------------------------------------------------------------------------
Config.Engine = {
	AmbientTemp = 22,
	IdleTemp = 62,
	MaxLoadTemp = 92,
	WarningTemp = 96,
	OverheatTemp = 104, -- performance derate + warnings
	CriticalTemp = 116, -- emergency shutdown
	HeatRate = 0.22, -- approach rate towards target temp per second
	CoolRateOffline = 0.06,
	OverheatDerate = 0.55, -- speed multiplier while overheating
	-- Startup stages: time offset (s) from activation for each stage.
	StartupStages = {
		{ Key = "Activate", At = 0.0, Label = "STARTUP INITIATED" },
		{ Key = "Screens", At = 0.5, Label = "DISPLAYS ONLINE" },
		{ Key = "Electrical", At = 1.3, Label = "ELECTRICAL BUS ONLINE" },
		{ Key = "PowerUp", At = 2.1, Label = "REACTOR SPIN-UP" },
		{ Key = "Audio", At = 2.9, Label = "ENGINE RAMPING" },
		{ Key = "Mechanical", At = 4.0, Label = "ACTUATORS ENGAGED" },
		{ Key = "Operational", At = 5.4, Label = "OPERATIONAL" },
		{ Key = "PilotLock", At = 5.8, Label = "PILOT LOCK ENGAGED" },
	},
	ShutdownStages = {
		{ Key = "InputsDisabled", At = 0.0, Label = "CONTROL INPUTS DISABLED" },
		{ Key = "WindDown", At = 0.4, Label = "ENGINE WIND-DOWN" },
		{ Key = "Settle", At = 1.8, Label = "ACTUATORS SETTLING" },
		{ Key = "DisplaysOff", At = 3.0, Label = "DISPLAYS POWERING DOWN" },
		{ Key = "Standby", At = 3.6, Label = "STANDBY" },
		{ Key = "PilotRelease", At = 3.9, Label = "PILOT LOCK RELEASED" },
	},
	MinStartCondition = 0.05, -- engine condition required to start
	EmergencyRestartLockout = 8,
}

------------------------------------------------------------------------------
-- Weapons
------------------------------------------------------------------------------
Config.Weapon = {
	FireInterval = 0.24,
	ProjectileSpeed = 520,
	Range = 900,
	Damage = 34,
	HeatPerShot = 0.085,
	CoolRate = 0.26, -- heat per second
	OverheatThreshold = 1.0,
	OverheatRecover = 0.35, -- heat level at which an overheat lockout ends
	ChargeTime = 0.0, -- reserved; the blaster fires without charge-up
	RecoilAngle = 1.6,
	AimTolerance = 6, -- degrees between claimed aim and gun limits the server accepts
	LockAssistCone = 9, -- degrees; locked fire steers towards the target inside this cone
	DamagedHeatMultiplier = 1.35, -- weapon condition < 50%
	MalfunctionCondition = 0.3,
	MalfunctionChance = 0.08,
	MalfunctionTime = 2.5,
	SplashRadius = 2.5,
	SplashFraction = 0.35,
}

------------------------------------------------------------------------------
-- Targeting
------------------------------------------------------------------------------
Config.Targeting = {
	Range = 650,
	ReconRangeMultiplier = 1.6,
	ScreenRadius = 0.16, -- fraction of the shorter screen side around the crosshair
	StickyRadius = 0.24, -- keep the current target until it leaves this radius
	SwitchCooldown = 0.25,
	AcquireTime = 0.35,
	LockTime = 1.4,
	LostGrace = 0.6, -- seconds a locked target may leave the cone before the lock breaks
	CockpitDamageLockMultiplier = 1.6,
	ScanDuration = 8,
	ScanCooldown = 20,
	TargetTag = "WalkerTarget",
}

------------------------------------------------------------------------------
-- Shield
------------------------------------------------------------------------------
Config.Shield = {
	MaxEnergy = 100,
	DrainPerSecond = 3.5,
	RegenPerSecond = 9,
	RegenDelay = 1.5, -- after taking a hit or deactivating
	MinActivateEnergy = 22,
	DepletedCooldown = 7,
	AbsorbEfficiency = 1.0, -- energy per point of damage absorbed
	FlickerCondition = 0.2, -- generator condition below which random drop-outs occur
	FlickerChancePerSecond = 0.08,
	ToggleCooldown = 0.75,
}

------------------------------------------------------------------------------
-- Components and damage
------------------------------------------------------------------------------
export type ComponentName = "LeftLeg" | "RightLeg" | "Body" | "Cockpit" | "Engine" | "Weapon" | "ShieldGenerator"

Config.Components = {
	Order = { "Body", "Cockpit", "Engine", "Weapon", "ShieldGenerator", "LeftLeg", "RightLeg" } :: { ComponentName },
	MaxHealth = {
		LeftLeg = 320,
		RightLeg = 320,
		Body = 650,
		Cockpit = 260,
		Engine = 360,
		Weapon = 230,
		ShieldGenerator = 210,
	},
	-- Weight of each component in the overall integrity figure.
	Weight = {
		LeftLeg = 1,
		RightLeg = 1,
		Body = 2.2,
		Cockpit = 1,
		Engine = 1.6,
		Weapon = 0.8,
		ShieldGenerator = 0.7,
	},
	Labels = {
		LeftLeg = "LEFT LEG",
		RightLeg = "RIGHT LEG",
		Body = "MAIN BODY",
		Cockpit = "COCKPIT",
		Engine = "ENGINE",
		Weapon = "WEAPON SYSTEM",
		ShieldGenerator = "SHIELD GENERATOR",
	},
	-- Fraction of a direct hit that also stresses the main body.
	StructuralSpill = 0.15,
	DamagedThreshold = 0.6, -- below: DAMAGED
	CriticalThreshold = 0.25, -- below: CRITICAL
	-- Destroyed when the main body fails or overall integrity drops below this.
	DestroyIntegrity = 0.1,
	-- Emergency mode when any component is critical or integrity below this.
	EmergencyIntegrity = 0.35,
}

------------------------------------------------------------------------------
-- Destruction and deployment
------------------------------------------------------------------------------
Config.Deployment = {
	WalkerFolderName = "Walkers", -- Workspace folder holding every deployed walker model
	DeployTime = 4.2,
	StowTime = 3.2,
	PadTag = "WalkerDeployPad",
	PadClearRadius = 14,
	MaxDeployDistance = 80, -- player must be this close to the pad
	RedeployCooldown = 12,
	WreckLifetime = 18,
	DestroyedRedeployCooldown = 25,
	ExitClearance = 7,
}

------------------------------------------------------------------------------
-- Operational modes
------------------------------------------------------------------------------
export type OpMode = "Combat" | "Recon" | "Training" | "Maintenance"

Config.OpModes = {
	Order = { "Combat", "Recon", "Training", "Maintenance" } :: { OpMode },
	Default = "Combat" :: OpMode,
	Combat = { Weapons = true, Shield = true, Scan = false, Movement = true, DamageEnabled = true, SpeedMultiplier = 1 },
	Recon = { Weapons = false, Shield = false, Scan = true, Movement = true, DamageEnabled = true, SpeedMultiplier = 1.15 },
	Training = { Weapons = true, Shield = true, Scan = true, Movement = true, DamageEnabled = false, SpeedMultiplier = 1 },
	Maintenance = { Weapons = false, Shield = false, Scan = false, Movement = false, DamageEnabled = true, SpeedMultiplier = 0 },
	SwitchCooldown = 2,
}

Config.Maintenance = {
	BayTag = "WalkerMaintenanceBay",
	BayRadius = 22,
	RepairRate = 28, -- health per second for the component under repair
	SupplyPerHealth = 0.1, -- bay supply consumed per health point repaired
	BayMaxSupply = 400,
	BaySupplyRegen = 4, -- per second
}

------------------------------------------------------------------------------
-- Training lessons (real checks against real events; see MissionService)
------------------------------------------------------------------------------
Config.Training = {
	Lessons = {
		{ Id = "startup", Title = "Engine startup", Description = "Start the engine from the cockpit." },
		{ Id = "walk", Title = "Locomotion", Description = "Travel 150 studs.", Goal = 150 },
		{ Id = "modes", Title = "Gait modes", Description = "Use Walk, Standard and Fast modes." },
		{ Id = "crouch", Title = "Crouch", Description = "Crouch and move while crouched." },
		{ Id = "jump", Title = "Jump practice", Description = "Complete 3 jumps.", Goal = 3 },
		{ Id = "lock", Title = "Target lock", Description = "Achieve a full lock on a training target." },
		{ Id = "weapons", Title = "Weapons", Description = "Destroy 2 training targets.", Goal = 2 },
		{ Id = "shield", Title = "Shield", Description = "Activate the shield." },
	},
}

------------------------------------------------------------------------------
-- Progression and statistics
------------------------------------------------------------------------------
Config.Progression = {
	BaseXP = 400, -- XP for level 1 -> 2
	Growth = 1.18,
	MaxLevel = 60,
	Awards = {
		DistancePer100 = 4,
		PilotMinute = 3,
		Hit = 2,
		TargetDestroyed = 25,
		WalkerDestroyed = 120,
		Deployment = 5,
		LessonComplete = 150,
	},
	DeploymentAwardCooldown = 90,
	RecentActivityLimit = 12,
	HistoryLimit = 40,
	MaxDistancePerSecond = 40, -- distance counted per second is clamped (anti-teleport)
}

Config.Persistence = {
	StoreName = "WalkerPilots_v1",
	KeyPrefix = "pilot_",
	AutosaveInterval = 120,
	MaxRetries = 5,
	RetryBaseDelay = 1.5,
	SessionLockTimeout = 300,
	LoadWaitForLock = 12,
}

------------------------------------------------------------------------------
-- Customization
------------------------------------------------------------------------------
Config.Customization = {
	-- Curated palette; selections are indices into these tables.
	ArmorPalette = {
		Color3.fromRGB(218, 214, 204), Color3.fromRGB(178, 176, 168), Color3.fromRGB(122, 124, 120),
		Color3.fromRGB(70, 74, 74), Color3.fromRGB(38, 40, 44), Color3.fromRGB(112, 120, 86),
		Color3.fromRGB(86, 96, 64), Color3.fromRGB(156, 138, 98), Color3.fromRGB(184, 152, 102),
		Color3.fromRGB(126, 88, 58), Color3.fromRGB(92, 104, 122), Color3.fromRGB(62, 80, 108),
		Color3.fromRGB(150, 60, 48), Color3.fromRGB(196, 118, 44), Color3.fromRGB(214, 180, 64),
		Color3.fromRGB(60, 118, 112), Color3.fromRGB(110, 70, 120), Color3.fromRGB(236, 236, 236),
	},
	LightPalette = {
		Color3.fromRGB(120, 230, 255), Color3.fromRGB(110, 255, 170), Color3.fromRGB(255, 214, 120),
		Color3.fromRGB(255, 120, 90), Color3.fromRGB(255, 255, 255), Color3.fromRGB(180, 140, 255),
	},
	Markings = { "None", "UnitNumber", "HazardStripes", "Chevrons", "ServiceTally" },
	Attachments = { "SensorMast", "SideLamps", "ArmorSkirts", "AntennaExtension", "PowerCells" },
	MaxAttachments = 3,
	ApplyCooldown = 2,
}

------------------------------------------------------------------------------
-- Pilot settings bounds (shared by SettingsSchema)
------------------------------------------------------------------------------
Config.Settings = {
	SaveDebounce = 3,
}

------------------------------------------------------------------------------
-- Camera
------------------------------------------------------------------------------
Config.Camera = {
	TransitionTime = 0.55,
	CockpitForwardOffset = 0.35,
	CockpitHeightOffset = 0.25,
	CockpitPitchLimit = 55,
	CockpitYawLimit = 120,
	ExternalPitchMin = -50,
	ExternalPitchMax = 35,
	ShakeFire = 0.18,
	ShakeLanding = 0.9,
	ShakeFootstep = 0.12,
	ShakeHit = 0.45,
	FastModeFovBoost = 6,
	BaseFov = 70,
}

------------------------------------------------------------------------------
-- Network and anti-abuse
------------------------------------------------------------------------------
Config.Network = {
	AimSendRate = 12, -- Hz, unreliable
	AttributeRate = 6, -- Hz for continuous attributes
	CommandBurst = 12, -- token bucket capacity per player
	CommandRefill = 8, -- tokens per second
	RequestBurst = 4,
	RequestRefill = 0.5,
	MovementSpeedTolerance = 1.3,
	MovementViolationLimit = 6,
	MovementViolationDecay = 1.5, -- violations forgiven per second
}

------------------------------------------------------------------------------
-- Visual effects and performance
------------------------------------------------------------------------------
Config.Effects = {
	MaxBolts = 64,
	BoltLength = 6,
	BoltWidth = 0.35,
	FootstepParticles = 10,
	LandingParticles = 26,
	DebrisLifetime = 6,
	MaxDebrisPerExplosion = 10,
	SmokeCondition = 0.5,
	SparkCondition = 0.3,
	ReactivePropTag = "WalkerReactive",
	ReactiveRadius = 7,
	ReactiveImpulse = 18,
	HeadlightRange = 60,
	HeadlightBrightness = 2.2,
}

Config.Animation = {
	FullRateDistance = 140,
	ReducedRateDistance = 320,
	ReducedRateHz = 20,
	FootRaycastRadius = 0.0,
	MaxHipFlex = 70,
	MaxKneeBend = 120,
	ShinAdaptFactor = 0.35,
	FootSlopeAlign = 0.85,
	BodySlopeCompensation = 0.45,
	DeployFoldDepth = 0.62, -- fraction of StandHeight lowered while folded
}

Config.Audio = {
	MaxFootstepRate = 8, -- per walker per second
	DefaultRollOffMin = 12,
	DefaultRollOffMax = 260,
}

------------------------------------------------------------------------------
-- Controls (default key bindings; the client may remap locally)
------------------------------------------------------------------------------
Config.Controls = {
	Forward = Enum.KeyCode.W,
	Backward = Enum.KeyCode.S,
	TurnLeft = Enum.KeyCode.A,
	TurnRight = Enum.KeyCode.D,
	Jump = Enum.KeyCode.Space,
	Crouch = Enum.KeyCode.C,
	CycleMode = Enum.KeyCode.LeftShift,
	Fire = Enum.UserInputType.MouseButton1,
	Lock = Enum.UserInputType.MouseButton2,
	SwitchTarget = Enum.KeyCode.Tab,
	Shield = Enum.KeyCode.F,
	Camera = Enum.KeyCode.V,
	Engine = Enum.KeyCode.E,
	Exit = Enum.KeyCode.X,
	Scan = Enum.KeyCode.Q,
	Diagnostics = Enum.KeyCode.G,
	Menu = Enum.KeyCode.M,
	Cursor = Enum.KeyCode.B, -- frees the mouse cursor to click cockpit / HUD buttons while piloting
}

------------------------------------------------------------------------------
-- Demonstration range (built by the server when enabled)
------------------------------------------------------------------------------
Config.TestRange = {
	Enabled = true,
	Origin = Vector3.new(0, 0, 0),
	BuildTerrain = true,
	TrainingTargets = 6,
	TargetHealth = 240,
	TargetRespawn = 12,
}

return Config
