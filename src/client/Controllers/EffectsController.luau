--!strict
-- Visual effects on this client, driven by server broadcasts (WalkerFx) and
-- replicated walker attributes:
--   * cannon bolts (pooled) travelling at the server's projectile speed,
--     removed at the matching impact;
--   * impacts, shield hits (the walker's shield bubble flares), target and
--     walker destruction (visual-only explosion, short-lived debris);
--   * footstep dust / splashes by surface (Effects/SurfaceFx);
--   * per walker: headlights with engine power, shield bubble while active,
--     smoke and sparks from badly damaged walkers, scan pulse.
-- Intensity follows the EffectsIntensity setting. Nothing here affects
-- gameplay: no collisions with players, no map damage.

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local SurfaceFx = require(script.Parent:WaitForChild("Effects"):WaitForChild("SurfaceFx"))

local EffectsController = {}

local BOLT_COLOR = Color3.fromRGB(255, 150, 60)
local BOLT_CORE = Color3.fromRGB(255, 236, 200)
local SHIELD_IDLE_TRANSPARENCY = 0.88

type Bolt = {
	Part: BasePart,
	Light: PointLight,
	Origin: Vector3,
	Direction: Vector3,
	Speed: number,
	Range: number,
	Travelled: number,
	ShotId: any,
	Active: boolean,
}

type WalkerFx = {
	Model: Model,
	Hull: BasePart?,
	Bubble: BasePart?,
	Lights: { SpotLight },
	Lenses: { BasePart },
	Smoke: ParticleEmitter?,
	Sparks: ParticleEmitter?,
	Flare: number,
	Connections: { RBXScriptConnection },
}

local controllers: { [string]: any } = {}
local folder: Folder
local intensity = 1
local bolts: { Bolt } = {}
local boltsByShot: { [any]: Bolt } = {}
local walkers: { [Model]: WalkerFx } = {}

local function newPart(name: string, size: Vector3, color: Color3, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

local function emitterAt(position: Vector3, props: { [string]: any }, count: number, lifetime: number)
	if count <= 0 or intensity <= 0 then
		return
	end
	local attachment = Instance.new("Attachment")
	attachment.WorldPosition = position
	attachment.Parent = Workspace.Terrain
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	for key, value in props do
		(emitter :: any)[key] = value
	end
	emitter.Parent = attachment
	emitter:Emit(math.max(1, math.floor(count * intensity + 0.5)))
	Debris:AddItem(attachment, lifetime + 0.5)
end

local function flash(position: Vector3, color: Color3, size: number, brightness: number, duration: number)
	if intensity <= 0 then
		return
	end
	local part = newPart("Flash", Vector3.one * size, color, Enum.Material.Neon)
	part.Shape = Enum.PartType.Ball
	part.CFrame = CFrame.new(position)
	part.Transparency = 0.15
	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = size * 6
	light.Brightness = brightness
	light.Parent = part
	part.Parent = folder
	local info = TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(part, info, { Transparency = 1, Size = Vector3.one * size * 1.8 }):Play()
	TweenService:Create(light, info, { Brightness = 0 }):Play()
	Debris:AddItem(part, duration + 0.1)
end

------------------------------------------------------------------------------
-- Bolts
------------------------------------------------------------------------------

local function acquireBolt(): Bolt?
	for _, bolt in bolts do
		if not bolt.Active then
			return bolt
		end
	end
	if #bolts >= Config.Effects.MaxBolts then
		return nil
	end
	local part = newPart("Bolt", Vector3.new(Config.Effects.BoltWidth, Config.Effects.BoltWidth, Config.Effects.BoltLength), BOLT_COLOR, Enum.Material.Neon)
	local core = newPart("Core", Vector3.new(Config.Effects.BoltWidth * 0.45, Config.Effects.BoltWidth * 0.45, Config.Effects.BoltLength * 0.9), BOLT_CORE, Enum.Material.Neon)
	local weld = Instance.new("WeldConstraint")
	core.Anchored = false
	core.CFrame = part.CFrame
	weld.Part0 = part
	weld.Part1 = core
	weld.Parent = part
	core.Parent = part
	local light = Instance.new("PointLight")
	light.Color = BOLT_COLOR
	light.Range = 10
	light.Brightness = 2
	light.Parent = part
	local bolt: Bolt = {
		Part = part,
		Light = light,
		Origin = Vector3.zero,
		Direction = Vector3.zAxis,
		Speed = 0,
		Range = 0,
		Travelled = 0,
		ShotId = nil,
		Active = false,
	}
	table.insert(bolts, bolt)
	return bolt
end

local function releaseBolt(bolt: Bolt)
	bolt.Active = false
	bolt.Part.Parent = nil
	if bolt.ShotId ~= nil and boltsByShot[bolt.ShotId] == bolt then
		boltsByShot[bolt.ShotId] = nil
	end
	bolt.ShotId = nil
end

local function placeBolt(bolt: Bolt)
	local head = bolt.Origin + bolt.Direction * bolt.Travelled
	local length = math.min(Config.Effects.BoltLength, bolt.Travelled)
	local centre = head - bolt.Direction * (length / 2)
	bolt.Part.CFrame = CFrame.lookAt(centre, centre + bolt.Direction)
end

local function spawnBolt(data: { [string]: any })
	local origin, direction = data.Origin, data.Direction
	if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" or direction.Magnitude < 1e-3 then
		return
	end
	local bolt = acquireBolt()
	if not bolt then
		return
	end
	bolt.Origin = origin
	bolt.Direction = direction.Unit
	bolt.Speed = if type(data.Speed) == "number" then data.Speed else Config.Weapon.ProjectileSpeed
	bolt.Range = if type(data.Range) == "number" then data.Range else Config.Weapon.Range
	bolt.Travelled = 0.5
	bolt.ShotId = data.ShotId
	bolt.Active = true
	if data.ShotId ~= nil then
		boltsByShot[data.ShotId] = bolt
	end
	placeBolt(bolt)
	bolt.Part.Parent = folder
	-- Muzzle flash.
	flash(origin, BOLT_COLOR, 1.4, 4, 0.12)
end

local function stepBolts(dt: number)
	for _, bolt in bolts do
		if bolt.Active then
			bolt.Travelled += bolt.Speed * dt
			if bolt.Travelled >= bolt.Range then
				releaseBolt(bolt)
			else
				placeBolt(bolt)
			end
		end
	end
end

------------------------------------------------------------------------------
-- Impacts and explosions
------------------------------------------------------------------------------

local function impact(data: { [string]: any })
	local bolt = boltsByShot[data.ShotId]
	if bolt then
		releaseBolt(bolt)
	end
	local position, normal = data.Position, data.Normal
	if typeof(position) ~= "Vector3" then
		return
	end
	if typeof(normal) ~= "Vector3" then
		normal = Vector3.yAxis
	end
	local kind = data.Kind
	if kind == "Shield" then
		return -- the ShieldHit broadcast handles the visual
	end
	flash(position, BOLT_COLOR, 1.8, 5, 0.18)
	emitterAt(position + normal * 0.2, {
		Texture = "rbxasset://textures/particles/sparkles_main.dds",
		Color = ColorSequence.new(BOLT_CORE, BOLT_COLOR),
		Size = NumberSequence.new(0.35, 0),
		Lifetime = NumberRange.new(0.25, 0.5),
		Speed = NumberRange.new(14, 30),
		SpreadAngle = Vector2.new(60, 60),
		Acceleration = Vector3.new(0, -Workspace.Gravity * 0.4, 0),
		LightEmission = 1,
		EmissionDirection = Enum.NormalId.Top,
		Orientation = Enum.ParticleOrientation.VelocityParallel,
	}, 14, 0.6)
	if kind == "World" then
		emitterAt(position + normal * 0.3, {
			Color = ColorSequence.new(Color3.fromRGB(120, 110, 100)),
			Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 3.5) }),
			Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.4), NumberSequenceKeypoint.new(1, 1) }),
			Lifetime = NumberRange.new(0.8, 1.4),
			Speed = NumberRange.new(4, 9),
			SpreadAngle = Vector2.new(40, 40),
			Drag = 3,
		}, 8, 1.5)
	end
end

local function explosion(position: Vector3, large: boolean)
	local scale = if large then 1 else 0.5
	local blast = Instance.new("Explosion")
	blast.Position = position
	blast.BlastPressure = 0 -- visual only: no physics push, no joint breaking
	blast.BlastRadius = 0
	blast.DestroyJointRadiusPercent = 0
	blast.ExplosionType = Enum.ExplosionType.NoCraters
	blast.Visible = intensity > 0
	blast.Parent = folder
	flash(position, Color3.fromRGB(255, 170, 90), 8 * scale, 8, 0.6)
	emitterAt(position, {
		Color = ColorSequence.new(Color3.fromRGB(60, 56, 52)),
		Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 3 * scale), NumberSequenceKeypoint.new(1, 12 * scale) }),
		Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.2), NumberSequenceKeypoint.new(1, 1) }),
		Lifetime = NumberRange.new(2.5, 4.5),
		Speed = NumberRange.new(6, 14),
		SpreadAngle = Vector2.new(180, 180),
		Acceleration = Vector3.new(0, 4, 0),
		Drag = 1.5,
	}, if large then 30 else 12, 5)
	-- Short-lived debris that only collides with the world (CanQuery off so it
	-- never blocks targeting or shots).
	local count = math.floor(Config.Effects.MaxDebrisPerExplosion * scale * intensity + 0.5)
	for _ = 1, count do
		local chunk = newPart("Debris", Vector3.new(math.random() * 1.2 + 0.4, math.random() * 0.6 + 0.2, math.random() * 1.2 + 0.4), Color3.fromRGB(70, 72, 70), Enum.Material.Metal)
		chunk.Anchored = false
		chunk.CanCollide = true
		chunk.CFrame = CFrame.new(position + Vector3.new(math.random() - 0.5, math.random(), math.random() - 0.5) * 2)
		chunk.Parent = folder
		chunk.AssemblyLinearVelocity = Vector3.new(math.random() - 0.5, math.random() * 0.8 + 0.6, math.random() - 0.5) * 60 * scale
		chunk.AssemblyAngularVelocity = Vector3.new(math.random(), math.random(), math.random()) * 10
		Debris:AddItem(chunk, Config.Effects.DebrisLifetime)
	end
end

------------------------------------------------------------------------------
-- Per walker
------------------------------------------------------------------------------

local function walkerById(id: any): WalkerFx?
	if type(id) ~= "string" then
		return nil
	end
	for model, fx in walkers do
		if model:GetAttribute(Attributes.WalkerId) == id then
			return fx
		end
	end
	return nil
end

local function makeEmitter(parent: Instance, props: { [string]: any }): ParticleEmitter
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	for key, value in props do
		(emitter :: any)[key] = value
	end
	emitter.Parent = parent
	return emitter
end

local function attach(model: Model)
	if walkers[model] then
		return
	end
	local hull = model:FindFirstChild("Hull", true)
	local bubble = model:FindFirstChild("ShieldBubble")
	local fx: WalkerFx = {
		Model = model,
		Hull = if hull and hull:IsA("BasePart") then hull else nil,
		Bubble = if bubble and bubble:IsA("BasePart") then bubble else nil,
		Lights = {},
		Lenses = {},
		Smoke = nil,
		Sparks = nil,
		Flare = 0,
		Connections = {},
	}
	local lights = model:FindFirstChild("Lights")
	if lights then
		for _, inst in lights:GetDescendants() do
			if inst:IsA("SpotLight") then
				table.insert(fx.Lights, inst)
			elseif inst:IsA("BasePart") then
				table.insert(fx.Lenses, inst)
			end
		end
	end
	if fx.Hull then
		local anchor = Instance.new("Attachment")
		anchor.Name = "DamageFx"
		anchor.Position = Vector3.new(0, 0.8, 0.8)
		anchor.Parent = fx.Hull
		fx.Smoke = makeEmitter(anchor, {
			Color = ColorSequence.new(Color3.fromRGB(45, 43, 41)),
			Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 6) }),
			Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 1) }),
			Lifetime = NumberRange.new(2, 3.5),
			Speed = NumberRange.new(2, 4),
			Acceleration = Vector3.new(0, 5, 0),
			SpreadAngle = Vector2.new(15, 15),
			Rate = 6,
			Drag = 0.8,
		})
		fx.Sparks = makeEmitter(anchor, {
			Texture = "rbxasset://textures/particles/sparkles_main.dds",
			Color = ColorSequence.new(Color3.fromRGB(255, 220, 150)),
			Size = NumberSequence.new(0.25, 0),
			Lifetime = NumberRange.new(0.2, 0.45),
			Speed = NumberRange.new(8, 16),
			SpreadAngle = Vector2.new(70, 70),
			Acceleration = Vector3.new(0, -60, 0),
			LightEmission = 1,
			Rate = 12,
		})
	end
	walkers[model] = fx
end

local function detach(model: Model)
	local fx = walkers[model]
	if fx then
		for _, c in fx.Connections do
			c:Disconnect()
		end
		walkers[model] = nil
	end
end

local function condition(model: Model): number
	local worst = 1
	for _, c in Config.Components.Order do
		local hp = model:GetAttribute(Attributes.Health(c))
		local max = model:GetAttribute(Attributes.HealthMax(c)) or (Config.Components.MaxHealth :: any)[c]
		if type(hp) == "number" and type(max) == "number" and max > 0 then
			worst = math.min(worst, hp / max)
		end
	end
	return worst
end

local function stepWalkers(dt: number)
	for model, fx in walkers do
		if not model.Parent then
			detach(model)
			continue
		end
		local power = model:GetAttribute(Attributes.PowerState)
		local enginePower = tonumber(model:GetAttribute(Attributes.EnginePower)) or 0
		local lit = (power == "OPERATIONAL" or power == "STARTING" or power == "SHUTTING_DOWN") and enginePower > 0.15
		for _, light in fx.Lights do
			light.Enabled = lit
			light.Brightness = Config.Effects.HeadlightBrightness * math.clamp(enginePower, 0, 1)
			light.Range = Config.Effects.HeadlightRange
		end
		for _, lens in fx.Lenses do
			lens.Material = if lit then Enum.Material.Neon else Enum.Material.Glass
		end
		local bubble = fx.Bubble
		if bubble then
			fx.Flare = math.max(0, fx.Flare - dt * 3)
			local active = model:GetAttribute(Attributes.ShieldActive) == true
			local energy = math.clamp(tonumber(model:GetAttribute(Attributes.ShieldEnergy)) or 0, 0, 1)
			local base = if active then SHIELD_IDLE_TRANSPARENCY + (1 - SHIELD_IDLE_TRANSPARENCY) * (1 - energy) * 0.6 else 1
			bubble.Transparency = math.clamp(base - fx.Flare * 0.5, 0, 1)
		end
		local cond = condition(model)
		local alive = power ~= "STORED"
		if fx.Smoke then
			fx.Smoke.Enabled = alive and intensity > 0 and (cond < Config.Effects.SmokeCondition or power == "DESTROYED")
			fx.Smoke.Rate = (if power == "DESTROYED" then 14 else 4 + (Config.Effects.SmokeCondition - cond) * 16) * intensity
		end
		if fx.Sparks then
			fx.Sparks.Enabled = alive and intensity > 0 and cond < Config.Effects.SparkCondition and power ~= "DESTROYED"
		end
	end
end

local function footstep(model: Model, _side: string, position: Vector3, normal: Vector3, material: Enum.Material, water: boolean, landing: boolean)
	if intensity <= 0 then
		return
	end
	local profile = SurfaceFx.Profile(material, water)
	local count = SurfaceFx.Count(profile, Config.Effects.FootstepParticles * (if landing then 2.5 else 1), intensity)
	if count <= 0 then
		return
	end
	local spread = if landing then 80 else 55
	emitterAt(position + normal * 0.2, {
		Color = ColorSequence.new(profile.Color),
		Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, profile.Size), NumberSequenceKeypoint.new(1, profile.Size * 2.5) }),
		Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 1) }),
		Lifetime = NumberRange.new(profile.Lifetime * 0.7, profile.Lifetime),
		Speed = NumberRange.new(profile.Speed * 0.5, profile.Speed),
		SpreadAngle = Vector2.new(spread, spread),
		Acceleration = Vector3.new(0, -profile.Gravity, 0),
		Drag = 2,
		EmissionDirection = Enum.NormalId.Top,
	}, count, profile.Lifetime)
	if profile.Sparks > 0 then
		emitterAt(position, {
			Texture = "rbxasset://textures/particles/sparkles_main.dds",
			Color = ColorSequence.new(Color3.fromRGB(255, 220, 160)),
			Size = NumberSequence.new(0.2, 0),
			Lifetime = NumberRange.new(0.15, 0.3),
			Speed = NumberRange.new(8, 14),
			SpreadAngle = Vector2.new(80, 80),
			LightEmission = 1,
		}, profile.Sparks, 0.4)
	end
	local _ = model
end

local function scanPulse(model: Model)
	local root = model:FindFirstChild("Root")
	if not root or not root:IsA("BasePart") or intensity <= 0 then
		return
	end
	local ring = newPart("ScanPulse", Vector3.new(0.3, 4, 4), Color3.fromRGB(120, 230, 210), Enum.Material.ForceField)
	ring.Shape = Enum.PartType.Cylinder
	ring.CFrame = CFrame.new(root.Position - Vector3.new(0, 10, 0)) * CFrame.Angles(0, 0, math.rad(90))
	ring.Transparency = 0.2
	ring.Parent = folder
	local reach = Config.Targeting.Range * 0.5
	TweenService:Create(ring, TweenInfo.new(2.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.3, reach, reach),
		Transparency = 1,
	}):Play()
	Debris:AddItem(ring, 2.4)
end

local function onFx(kind: string, data: { [string]: any })
	if kind == "Bolt" then
		spawnBolt(data)
	elseif kind == "Impact" then
		impact(data)
	elseif kind == "ShieldHit" then
		local fx = walkerById(data.WalkerId)
		if fx then
			fx.Flare = 1
		end
		if typeof(data.Position) == "Vector3" then
			flash(data.Position, Color3.fromRGB(120, 200, 255), 2.4, 4, 0.25)
		end
	elseif kind == "Destroyed" then
		if typeof(data.Position) == "Vector3" then
			explosion(data.Position, true)
		end
	elseif kind == "TargetDestroyed" then
		if typeof(data.Position) == "Vector3" then
			explosion(data.Position, false)
		end
	elseif kind == "ComponentFailure" then
		local fx = walkerById(data.WalkerId)
		if fx and fx.Hull then
			flash(fx.Hull.Position, Color3.fromRGB(255, 200, 120), 2, 5, 0.3)
		end
	end
end

function EffectsController.Init(registry: { [string]: any })
	controllers = registry
end

function EffectsController.Start()
	local existing = Workspace:FindFirstChild("WalkerFx")
	if existing and existing:IsA("Folder") then
		folder = existing
	else
		folder = Instance.new("Folder")
		folder.Name = "WalkerFx"
		folder.Parent = Workspace
	end
	local settings = controllers.SettingsController
	if settings then
		intensity = math.clamp(tonumber(settings.Get("EffectsIntensity")) or 1, 0, 1)
		settings.Changed:Connect(function(key: string, value: any)
			if key == "EffectsIntensity" then
				intensity = math.clamp(tonumber(value) or 1, 0, 1)
			end
		end)
	end
	WalkerWatcher.WalkerAdded:Connect(attach)
	WalkerWatcher.WalkerRemoving:Connect(detach)
	for _, model in WalkerWatcher.All() do
		attach(model)
	end
	local animator = controllers.WalkerAnimator
	if animator then
		animator.Footstep:Connect(footstep)
	end
	Net.Fx:Connect(onFx)
	-- Scan pulse when the piloted walker starts a scan.
	local scanConnection: RBXScriptConnection? = nil
	local function watchScan(model: Model?)
		if scanConnection then
			scanConnection:Disconnect()
			scanConnection = nil
		end
		if model then
			scanConnection = model:GetAttributeChangedSignal(Attributes.ScanUntil):Connect(function()
				local untilTime = tonumber(model:GetAttribute(Attributes.ScanUntil)) or 0
				if untilTime > Workspace:GetServerTimeNow() then
					scanPulse(model)
					local audio = controllers.AudioController
					if audio then
						audio.Ui("ScanPulse")
					end
				end
			end)
		end
	end
	WalkerWatcher.PilotChanged:Connect(watchScan)
	watchScan(WalkerWatcher.Piloted())
	RunService.Heartbeat:Connect(function(dt: number)
		stepBolts(dt)
		stepWalkers(dt)
	end)
end

return EffectsController
