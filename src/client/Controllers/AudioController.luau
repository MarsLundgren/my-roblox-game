--!strict
-- All walker audio on this client, from the generated library (Audio/SoundLibrary):
--   * per walker: engine idle / run loops (cross-faded by engine power and
--     speed), actuator whine while moving, shield hum, spark crackle when badly
--     damaged; one-shots on state changes (deploy, stow, startup, shutdown,
--     crouch, jump, landing, shield up / down / depleted, overheat);
--   * footsteps from WalkerAnimator, by surface material;
--   * combat and damage from the server's WalkerFx broadcasts;
--   * cockpit alarms for the walker this player pilots;
--   * interface sounds through AudioController.Ui(name).
-- Volumes follow the MasterVolume setting. Sounds without an uploaded asset id
-- are skipped (see docs/AUDIO.md).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))
local SoundLibrary = require(Shared:WaitForChild("Audio"):WaitForChild("SoundLibrary"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))

local AudioController = {}

type WalkerAudio = {
	Model: Model,
	Anchor: BasePart,
	Loops: { [string]: Sound },
	Power: string,
	Motion: string,
	Crouch: boolean,
	Shield: boolean,
	Overheated: boolean,
	Connections: { RBXScriptConnection },
}

local controllers: { [string]: any } = {}
local walkers: { [Model]: WalkerAudio } = {}
local master = 0.8
local fxFolder: Folder? = nil
local uiGroup: SoundGroup? = nil
local cockpitLoops: { [string]: Sound } = {}

local FOOTSTEP_BY_MATERIAL: { [Enum.Material]: string } = {
	[Enum.Material.Metal] = "FootstepMetal",
	[Enum.Material.DiamondPlate] = "FootstepMetal",
	[Enum.Material.CorrodedMetal] = "FootstepMetal",
	[Enum.Material.Foil] = "FootstepMetal",
	[Enum.Material.Concrete] = "FootstepConcrete",
	[Enum.Material.Rock] = "FootstepConcrete",
	[Enum.Material.Slate] = "FootstepConcrete",
	[Enum.Material.Basalt] = "FootstepConcrete",
	[Enum.Material.Brick] = "FootstepConcrete",
	[Enum.Material.Cobblestone] = "FootstepConcrete",
	[Enum.Material.Granite] = "FootstepConcrete",
	[Enum.Material.Marble] = "FootstepConcrete",
	[Enum.Material.Pavement] = "FootstepConcrete",
	[Enum.Material.Asphalt] = "FootstepConcrete",
	[Enum.Material.SmoothPlastic] = "FootstepConcrete",
	[Enum.Material.Plastic] = "FootstepConcrete",
	[Enum.Material.Sand] = "FootstepSand",
	[Enum.Material.Sandstone] = "FootstepSand",
	[Enum.Material.Salt] = "FootstepSand",
	[Enum.Material.Grass] = "FootstepGrass",
	[Enum.Material.LeafyGrass] = "FootstepGrass",
	[Enum.Material.Snow] = "FootstepSnow",
	[Enum.Material.Ice] = "FootstepSnow",
	[Enum.Material.Glacier] = "FootstepSnow",
	[Enum.Material.Water] = "FootstepWater",
}

local function footstepSound(material: Enum.Material, water: boolean): string
	if water then
		return "FootstepWater"
	end
	return FOOTSTEP_BY_MATERIAL[material] or "FootstepDirt"
end

local function effectsFolder(): Folder
	local folder = fxFolder
	if folder and folder.Parent then
		return folder
	end
	local created = Instance.new("Folder")
	created.Name = "WalkerAudioFx"
	created.Parent = Workspace
	fxFolder = created
	return created
end

-- One-shot positional sound at a world point.
local function playAt(name: string, position: Vector3, volumeScale: number?, pitch: number?)
	local anchor = Instance.new("Attachment")
	anchor.Name = name
	anchor.WorldPosition = position
	local terrain = Workspace.Terrain
	anchor.Parent = terrain
	local sound = SoundLibrary.Create(name, anchor, master * (volumeScale or 1))
	if not sound then
		anchor:Destroy()
		return
	end
	sound.PlaybackSpeed = pitch or (0.95 + math.random() * 0.1)
	sound:Play()
	local info = SoundLibrary.Info(name)
	task.delay((if info then info.Duration else 3) / sound.PlaybackSpeed + 0.5, function()
		anchor:Destroy()
	end)
end

-- One-shot attached to a walker (follows it).
local function playOn(audio: WalkerAudio, name: string, volumeScale: number?)
	local sound = SoundLibrary.Create(name, audio.Anchor, master * (volumeScale or 1))
	if not sound then
		return
	end
	sound:Play()
	sound.Ended:Once(function()
		sound:Destroy()
	end)
end

local function loopOn(audio: WalkerAudio, name: string): Sound?
	local existing = audio.Loops[name]
	if existing then
		return existing
	end
	local sound = SoundLibrary.Create(name, audio.Anchor, 0)
	if not sound then
		return nil
	end
	sound.Volume = 0
	sound:Play()
	audio.Loops[name] = sound
	return sound
end

local function setLoop(audio: WalkerAudio, name: string, level: number, dt: number, rate: number?)
	local sound = audio.Loops[name]
	if level <= 0.001 and not sound then
		return
	end
	sound = sound or loopOn(audio, name)
	if not sound then
		return
	end
	local base = (sound:GetAttribute("BaseVolume") :: number?) or 0.5
	local target = base * master * level
	local k = 1 - math.exp(-(rate or 4) * dt)
	sound.Volume += (target - sound.Volume) * k
end

local function isPilot(model: Model): boolean
	return WalkerWatcher.Piloted() == model
end

local function onPower(audio: WalkerAudio, power: string)
	local previous = audio.Power
	audio.Power = power
	if power == previous then
		return
	end
	if power == "DEPLOYING" then
		playOn(audio, "DeployUnfold")
	elseif power == "STOWING" then
		playOn(audio, "StowFold")
	elseif power == "STARTING" then
		playOn(audio, "EngineStartup")
		if isPilot(audio.Model) then
			AudioController.Ui("DisplayBoot")
		end
	elseif power == "SHUTTING_DOWN" then
		playOn(audio, "EngineShutdown")
	elseif power == "STANDBY" and (previous == "SHUTTING_DOWN" or previous == "OPERATIONAL") then
		playOn(audio, "EngineCooling", 0.8)
	end
end

local function onMotion(audio: WalkerAudio, motion: string)
	local previous = audio.Motion
	audio.Motion = motion
	if motion == previous then
		return
	end
	if motion == "JUMP_PREP" then
		playOn(audio, "JumpCharge")
	elseif motion == "AIRBORNE" then
		playOn(audio, "JumpLaunch")
	elseif motion == "LANDING" then
		playOn(audio, "LandingHeavy")
	end
end

local function attach(model: Model)
	if walkers[model] then
		return
	end
	local root = model:FindFirstChild("Root")
	if not root or not root:IsA("BasePart") then
		return
	end
	local audio: WalkerAudio = {
		Model = model,
		Anchor = root,
		Loops = {},
		Power = tostring(model:GetAttribute(Attributes.PowerState) or "STORED"),
		Motion = tostring(model:GetAttribute(Attributes.MotionState) or "IDLE"),
		Crouch = model:GetAttribute(Attributes.Crouch) == true,
		Shield = model:GetAttribute(Attributes.ShieldActive) == true,
		Overheated = model:GetAttribute(Attributes.Overheated) == true,
		Connections = {},
	}
	walkers[model] = audio
	table.insert(audio.Connections, model:GetAttributeChangedSignal(Attributes.PowerState):Connect(function()
		onPower(audio, tostring(model:GetAttribute(Attributes.PowerState)))
	end))
	table.insert(audio.Connections, model:GetAttributeChangedSignal(Attributes.MotionState):Connect(function()
		onMotion(audio, tostring(model:GetAttribute(Attributes.MotionState)))
	end))
	table.insert(audio.Connections, model:GetAttributeChangedSignal(Attributes.Crouch):Connect(function()
		local crouch = model:GetAttribute(Attributes.Crouch) == true
		if crouch ~= audio.Crouch then
			audio.Crouch = crouch
			playOn(audio, "CrouchHydraulic", 0.9)
		end
	end))
	table.insert(audio.Connections, model:GetAttributeChangedSignal(Attributes.ShieldActive):Connect(function()
		local active = model:GetAttribute(Attributes.ShieldActive) == true
		if active == audio.Shield then
			return
		end
		audio.Shield = active
		if active then
			playOn(audio, "ShieldUp")
		elseif model:GetAttribute(Attributes.ShieldFailed) == true or (tonumber(model:GetAttribute(Attributes.ShieldEnergy)) or 1) <= 0.5 then
			playOn(audio, "ShieldDepleted")
		else
			playOn(audio, "ShieldDown")
		end
	end))
	table.insert(audio.Connections, model:GetAttributeChangedSignal(Attributes.Overheated):Connect(function()
		local hot = model:GetAttribute(Attributes.Overheated) == true
		if hot ~= audio.Overheated then
			audio.Overheated = hot
			if hot then
				playOn(audio, "WeaponOverheat")
			else
				playOn(audio, "WeaponReady", 0.8)
			end
		end
	end))
end

local function detach(model: Model)
	local audio = walkers[model]
	if not audio then
		return
	end
	for _, c in audio.Connections do
		c:Disconnect()
	end
	for _, sound in audio.Loops do
		sound:Destroy()
	end
	walkers[model] = nil
end

local function onFootstep(model: Model, _side: string, position: Vector3, _normal: Vector3, material: Enum.Material, water: boolean, landing: boolean)
	if not walkers[model] then
		return
	end
	local mode = tostring(model:GetAttribute(Attributes.MoveMode) or "")
	local crouch = model:GetAttribute(Attributes.Crouch) == true
	local scale = if landing then 1.1 elseif mode == "Walk" then 0.75 elseif mode == "Fast" then 1 else 0.9
	if crouch then
		scale *= 0.7
	end
	playAt(footstepSound(material, water), position, scale)
	if not landing and math.random() < 0.35 then
		playAt("HydraulicHiss", position + Vector3.new(0, 6, 0), 0.35)
	end
end

local function walkerById(id: any): Model?
	if type(id) ~= "string" then
		return nil
	end
	for model in walkers do
		if model:GetAttribute(Attributes.WalkerId) == id then
			return model
		end
	end
	return nil
end

local function onFx(kind: string, data: { [string]: any })
	local position = data.Position
	if kind == "Bolt" then
		if typeof(data.Origin) == "Vector3" then
			playAt("BlasterFire", data.Origin, 1, 0.97 + math.random() * 0.06)
		end
	elseif kind == "Impact" then
		if typeof(position) == "Vector3" then
			local hitKind = data.Kind
			if hitKind == "Armor" or hitKind == "Target" then
				playAt("BoltImpactArmor", position)
			elseif hitKind ~= "Shield" then
				playAt("BoltImpactWorld", position)
			end
		end
	elseif kind == "ShieldHit" then
		if typeof(position) == "Vector3" then
			playAt("ShieldHitZap", position)
		end
	elseif kind == "ComponentFailure" then
		local model = walkerById(data.WalkerId)
		local audio = model and walkers[model]
		if audio then
			playOn(audio, if data.Component == "Engine" then "EngineFailure" else "ComponentFailure")
			if isPilot(audio.Model) then
				AudioController.Ui("SystemFailure")
			end
		end
	elseif kind == "Destroyed" then
		if typeof(position) == "Vector3" then
			playAt("ExplosionLarge", position, 1, 1)
		end
	elseif kind == "TargetDestroyed" then
		if typeof(position) == "Vector3" then
			playAt("ExplosionSmall", position)
		end
	elseif kind == "Jammed" then
		local model = walkerById(data.WalkerId)
		local audio = model and walkers[model]
		if audio then
			playOn(audio, "WeaponJam")
		end
	elseif kind == "Malfunction" then
		local model = walkerById(data.WalkerId)
		local audio = model and walkers[model]
		if audio then
			if data.Kind == "EmergencyShutdown" then
				playOn(audio, "EmergencyShutdown")
			elseif data.Kind == "EngineFailure" then
				playOn(audio, "EngineFailure")
			else
				playOn(audio, "MetalStress")
			end
		end
	end
end

local function health(model: Model, component: string): number
	local hp = tonumber(model:GetAttribute(Attributes.Health(component)))
	local max = tonumber(model:GetAttribute(Attributes.HealthMax(component))) or (Config.Components.MaxHealth :: any)[component] or 100
	return if hp then math.clamp(hp / math.max(max, 1), 0, 1) else 1
end

local function setCockpitLoop(name: string, on: boolean)
	local sound = cockpitLoops[name]
	if on and not sound then
		local created = SoundLibrary.Create(name, uiGroup or SoundService, master)
		if created then
			created:Play()
			cockpitLoops[name] = created
		end
	elseif not on and sound then
		sound:Destroy()
		cockpitLoops[name] = nil
	end
end

local function onStep(dt: number)
	local piloted = WalkerWatcher.Piloted()
	for model, audio in walkers do
		if not model.Parent then
			detach(model)
			continue
		end
		local power = audio.Power
		local running = power == "OPERATIONAL" or power == "STARTING" or power == "SHUTTING_DOWN"
		local enginePower = math.clamp(tonumber(model:GetAttribute(Attributes.EnginePower)) or 0, 0, 1)
		local velocity = audio.Anchor.AssemblyLinearVelocity
		local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
		local limit = math.max(tonumber(model:GetAttribute(Attributes.SpeedLimit)) or 20, 1)
		local load = math.clamp(speed / limit, 0, 1)
		local engineLevel = if running then enginePower else 0
		setLoop(audio, "EngineIdleLoop", engineLevel * (1 - 0.7 * load), dt, 3)
		setLoop(audio, "EngineRunLoop", engineLevel * load, dt, 3)
		local run = audio.Loops.EngineRunLoop
		if run then
			run.PlaybackSpeed = 0.9 + 0.2 * load
		end
		local moving = power == "OPERATIONAL" and speed > 0.8 and audio.Motion ~= "AIRBORNE"
		setLoop(audio, "ServoWhir", if moving then 0.4 + 0.6 * load else 0, dt, 6)
		local whir = audio.Loops.ServoWhir
		if whir then
			whir.PlaybackSpeed = 0.85 + 0.35 * load
		end
		setLoop(audio, "ShieldLoop", if audio.Shield then 1 else 0, dt, 5)
		local worst = math.min(health(model, "Engine"), health(model, "Hull"), health(model, "LeftLeg"), health(model, "RightLeg"))
		local sparking = power ~= "STORED" and worst < Config.Effects.SparkCondition
		setLoop(audio, "SparksLoop", if sparking then 1 else 0, dt, 3)
	end

	-- Cockpit alarms (pilot only).
	local critical, warning, locking = false, false, false
	if piloted and walkers[piloted] and walkers[piloted].Power ~= "DESTROYED" then
		critical = piloted:GetAttribute(Attributes.Emergency) == true
		local temp = tonumber(piloted:GetAttribute(Attributes.EngineTemp)) or 0
		warning = not critical and temp >= Config.Engine.WarningTemp
		local targeting = controllers.TargetingController
		if targeting and type(targeting.LockStage) == "function" then
			local stage = (targeting.LockStage :: any)()
			locking = stage ~= nil and stage ~= "None" and stage ~= "Locked"
		end
	end
	setCockpitLoop("AlarmCritical", critical)
	setCockpitLoop("AlarmWarning", warning)
	setCockpitLoop("LockAcquiring", locking)
end

-- Flat (non-positional) interface sound for this player.
function AudioController.Ui(name: string, volumeScale: number?)
	local sound = SoundLibrary.Create(name, uiGroup or SoundService, master * (volumeScale or 1))
	if not sound then
		return
	end
	sound:Play()
	sound.Ended:Once(function()
		sound:Destroy()
	end)
end

function AudioController.PlayAt(name: string, position: Vector3, volumeScale: number?)
	playAt(name, position, volumeScale)
end

function AudioController.Available(): boolean
	return SoundLibrary.Has("UiClick")
end

local function applyMaster(value: any)
	master = math.clamp(tonumber(value) or 0.8, 0, 1)
	for _, sound in cockpitLoops do
		sound.Volume = ((sound:GetAttribute("BaseVolume") :: number?) or 0.5) * master
	end
end

function AudioController.Init(registry: { [string]: any })
	controllers = registry
end

function AudioController.Start()
	local group = Instance.new("SoundGroup")
	group.Name = "WalkerCockpit"
	group.Parent = SoundService
	uiGroup = group
	effectsFolder()
	local settings = controllers.SettingsController
	if settings then
		applyMaster(settings.Get("MasterVolume"))
		settings.Changed:Connect(function(key: string, value: any)
			if key == "MasterVolume" then
				applyMaster(value)
			end
		end)
	end
	if not AudioController.Available() then
		warn("[Walker] Sound ids are not uploaded yet; audio is silent. See docs/AUDIO.md.")
	end
	WalkerWatcher.WalkerAdded:Connect(attach)
	WalkerWatcher.WalkerRemoving:Connect(detach)
	for _, model in WalkerWatcher.All() do
		attach(model)
	end
	local animator = controllers.WalkerAnimator
	if animator then
		animator.Footstep:Connect(onFootstep)
	end
	Net.Fx:Connect(onFx)
	Net.Notify:Connect(function(kind: string, data: { [string]: any })
		if kind == "Notice" then
			local level = data.Level
			if level == "Warning" or level == "Critical" then
				AudioController.Ui("NotificationWarning")
			else
				AudioController.Ui("NotificationPing", 0.8)
			end
		elseif kind == "LevelUp" or kind == "Lesson" then
			AudioController.Ui("UiConfirm")
		end
	end)
	RunService.Heartbeat:Connect(onStep)
end

return AudioController
