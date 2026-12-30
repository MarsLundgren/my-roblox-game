--!strict
-- Combat service: weapon firing (validated against power, op mode, weapon
-- condition, jams, heat and fire rate), server-simulated projectiles fired from the
-- real muzzle and clamped to the gun's mechanical limits, hit resolution with
-- component damage routing, the training-target registry and lock validation.
--
-- Projectiles are plain pooled tables advanced every Heartbeat with raycasts; the
-- server never creates projectile Instances. Visuals are broadcast as WalkerFx
-- "Bolt" / "Impact" / "TargetDestroyed" / "Jammed" and drawn by clients.
-- Combat never touches statistics: Stats listens to Combat.Events.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Attributes = require(Shared.Attributes)
local HeatModel = require(Shared.Sim.HeatModel)
local Guard = require(Shared.Net.Guard)
local Remotes = require(Shared.Net.Remotes)
local Signal = require(Shared.Util.Signal)
local Maid = require(Shared.Util.Maid)
local Manifest = require(Shared.Rig.RigManifest)

local Types = require(script.Parent.Parent.Types)
local WalkerRegistry = require(script.Parent.Parent.WalkerRegistry)
local Ballistics = require(script.Parent.Range.Ballistics)
local MissionRules = require(script.Parent.Range.MissionRules)

type WalkerRecord = Types.WalkerRecord

local Combat = {}

-- Fired(record, shooter: Player)
-- Hit(record: WalkerRecord?, targetModel: Model?, shooter: Player?, damage: number, component: string?)
-- TargetDestroyed(targetModel: Model, shooter: Player?)
Combat.Events = {
	Fired = Signal.new(),
	Hit = Signal.new(),
	TargetDestroyed = Signal.new(),
}

------------------------------------------------------------------------------
-- Tuning that has no Config entry (kept local and named; see report)
------------------------------------------------------------------------------
local FIRE_JITTER = 0.04 -- s a shot may arrive early (network timing) without raising the sustained rate
local MIN_AIM_DISTANCE = 2 -- aim points closer than this to the muzzle use the barrel direction
local LOCK_RANGE_SLACK = 1.05 -- server/client position difference allowance on lock range
local LOS_END_SLACK = 2.5 -- an occluder this close to the target centre does not block the lock
local CHARACTER_DAMAGE = 45 -- damage a bolt does to an on-foot character's Humanoid
local MAX_PROJECTILES = 256 -- hard cap on simultaneously simulated bolts
local SPLASH_PREFILTER = 32 -- studs; walkers whose root is farther from an impact cannot be splashed
local SHIELD_PROBE_FACTOR = 2.2 -- probe this many bubble radii past a shield entry for the component
local TARGET_ID_LENGTH = 64

local FIRE_LIMITS = Ballistics.Limits(Config.Weapon.AimTolerance)
local LOCK_LIMITS = Ballistics.Limits(Config.Weapon.AimTolerance)
local TARGET_TAG = Config.Targeting.TargetTag

type ServiceTable = { [string]: any }
local services: ServiceTable = {}

local maid = Maid.new()
local rng = Random.new()
local fxRemote: RemoteEvent? = nil

------------------------------------------------------------------------------
-- Walker bookkeeping (roots are excluded from bolt raycasts so hits land on the
-- visual pieces, which carry the Component attribute)
------------------------------------------------------------------------------
local walkers: { WalkerRecord } = {}
local roots: { Instance } = {}

local function trackWalker(record: WalkerRecord)
	if table.find(walkers, record) then
		return
	end
	table.insert(walkers, record)
	table.insert(roots, record.Root)
end

local function untrackWalker(record: WalkerRecord)
	local index = table.find(walkers, record)
	if index then
		table.remove(walkers, index)
	end
	local rootIndex = table.find(roots, record.Root)
	if rootIndex then
		table.remove(roots, rootIndex)
	end
end

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------
local function now(): number
	return Workspace:GetServerTimeNow()
end

local function broadcast(kind: string, data: { [string]: any })
	local remote = fxRemote
	if remote then
		remote:FireAllClients(kind, data)
	end
end

local function notify(player: Player?, text: string, level: string)
	local controller = services.VehicleController
	if player and controller then
		controller.Notify(player, text, level)
	end
end

local function rigScale(record: WalkerRecord): number
	local scale = (record.Rig :: any).Scale
	return if type(scale) == "number" and scale > 0 then scale else Config.Rig.Scale
end

local function modeAllowsDamage(record: WalkerRecord): boolean
	local rules = MissionRules.ModeRules(record.OpMode)
	return rules == nil or rules.DamageEnabled
end

-- Rest frame of the Gun segment pivot (hull-aligned). The server never animates, so the
-- segment part sits at its rest pose relative to the replicated root.
local function gunPivot(record: WalkerRecord): CFrame
	local gun = record.Rig.Segments.Gun
	if gun and gun.Parent then
		return gun.CFrame
	end
	local scale = rigScale(record)
	return record.Root.CFrame * CFrame.new(-Config.Rig.RootOffset * scale) * CFrame.new(Manifest.Segments.Gun.Pivot * scale)
end

local function muzzleOffset(record: WalkerRecord): Vector3
	local muzzle = record.Rig.Muzzle
	local gun = record.Rig.Segments.Gun
	if muzzle and gun and muzzle.Parent == gun then
		return muzzle.Position
	end
	return Ballistics.MuzzleOffset(rigScale(record))
end

-- Model-space frame of a walker (origin on the ground under the hips while standing).
local function modelFrame(record: WalkerRecord): CFrame
	return record.Root.CFrame * CFrame.new(-Config.Rig.RootOffset * rigScale(record))
end

local function isComponent(name: any): boolean
	return type(name) == "string" and (Config.Components.MaxHealth :: any)[name] ~= nil
end

-- Component hit when a bolt strikes `part` of `record`'s model.
local function componentForPart(record: WalkerRecord, part: Instance): string
	local tagged = part:GetAttribute(Attributes.PartComponent)
	if isComponent(tagged) then
		return tagged :: string
	end
	if part == record.Seat then
		return "Cockpit"
	end
	local cockpit = record.Model:FindFirstChild("Cockpit")
	if cockpit and part:IsDescendantOf(cockpit) then
		return "Cockpit"
	end
	return "Body"
end

local function characterFromPart(part: Instance): Model?
	local model = part:FindFirstAncestorOfClass("Model")
	while model do
		if model:FindFirstChildOfClass("Humanoid") then
			return model
		end
		model = model:FindFirstAncestorOfClass("Model")
	end
	return nil
end

------------------------------------------------------------------------------
-- Target registry
------------------------------------------------------------------------------
type TargetEntry = {
	Id: string,
	Model: Model,
	Alive: boolean,
	Saved: { [Instance]: { [string]: any } },
	Maid: Maid.Maid,
}

local targetsById: { [string]: TargetEntry } = {}
local targetsByModel: { [Model]: TargetEntry } = {}
local targetCounter = 0

local function numberAttribute(instance: Instance, name: string): number?
	local value = instance:GetAttribute(name)
	if Guard.IsFiniteNumber(value) then
		return value :: number
	end
	return nil
end

local function nextTargetId(): string
	repeat
		targetCounter += 1
	until targetsById["TGT-" .. string.format("%03d", targetCounter)] == nil
	return "TGT-" .. string.format("%03d", targetCounter)
end

local function targetFromPart(part: Instance): TargetEntry?
	local current: Instance? = part
	while current and current ~= Workspace do
		if current:IsA("Model") then
			local entry = targetsByModel[current]
			if entry then
				return entry
			end
		end
		current = current.Parent
	end
	return nil
end

local function unregisterTarget(entry: TargetEntry)
	if targetsByModel[entry.Model] ~= entry then
		return
	end
	targetsByModel[entry.Model] = nil
	if targetsById[entry.Id] == entry then
		targetsById[entry.Id] = nil
	end
	entry.Maid:Destroy()
end

-- Hides a destroyed target (keeps it in place for its respawn).
local function hideTarget(entry: TargetEntry)
	table.clear(entry.Saved)
	for _, descendant in entry.Model:GetDescendants() do
		if descendant:IsA("BasePart") then
			entry.Saved[descendant] = {
				Transparency = descendant.Transparency,
				CanCollide = descendant.CanCollide,
				CanQuery = descendant.CanQuery,
				CanTouch = descendant.CanTouch,
			}
			descendant.Transparency = 1
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
		elseif descendant:IsA("Decal") then
			entry.Saved[descendant] = { Transparency = descendant.Transparency }
			descendant.Transparency = 1
		elseif descendant:IsA("LayerCollector") then
			entry.Saved[descendant] = { Enabled = descendant.Enabled }
			descendant.Enabled = false
		elseif descendant:IsA("Light") then
			entry.Saved[descendant] = { Enabled = descendant.Enabled }
			descendant.Enabled = false
		elseif descendant:IsA("ParticleEmitter") then
			entry.Saved[descendant] = { Enabled = descendant.Enabled }
			descendant.Enabled = false
		end
	end
end

local function respawnTarget(entry: TargetEntry)
	if targetsByModel[entry.Model] ~= entry then
		return
	end
	for instance, saved in entry.Saved do
		if instance.Parent then
			for property, value in saved do
				(instance :: any)[property] = value
			end
		end
	end
	table.clear(entry.Saved)
	local maxHealth = numberAttribute(entry.Model, Attributes.TargetMaxHealth) or Config.TestRange.TargetHealth
	entry.Model:SetAttribute(Attributes.TargetHealth, maxHealth)
	entry.Alive = true
end

local function destroyTarget(entry: TargetEntry, shooter: Player?)
	entry.Alive = false
	entry.Model:SetAttribute(Attributes.TargetHealth, 0)
	local position = entry.Model:GetPivot().Position
	local primary = entry.Model.PrimaryPart
	if primary then
		position = primary.Position
	end
	broadcast("TargetDestroyed", { TargetId = entry.Id, Position = position })
	Combat.Events.TargetDestroyed:Fire(entry.Model, shooter)
	hideTarget(entry)
	entry.Maid:Add(
		task.delay(Config.TestRange.TargetRespawn, function()
			respawnTarget(entry)
		end),
		"Respawn"
	)
end

-- Registers a target model: fills TargetName / TargetClass / TargetHealth /
-- TargetMaxHealth / TargetId defaults, ensures a unique id and the target tag.
function Combat.RegisterTarget(model: Model)
	if typeof(model) ~= "Instance" or not model:IsA("Model") then
		warn("[Combat] RegisterTarget expects a Model")
		return
	end
	if targetsByModel[model] then
		return
	end
	local primary = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart", true)
	if not primary then
		warn("[Combat] target " .. model:GetFullName() .. " has no BasePart; ignored")
		return
	end
	model.PrimaryPart = primary

	local name = model:GetAttribute(Attributes.TargetName)
	if type(name) ~= "string" or name == "" then
		model:SetAttribute(Attributes.TargetName, string.upper(model.Name))
	end
	local class = model:GetAttribute(Attributes.TargetClass)
	if type(class) ~= "string" or class == "" then
		model:SetAttribute(Attributes.TargetClass, "TRAINING TARGET")
	end
	local maxHealth = numberAttribute(model, Attributes.TargetMaxHealth)
	if not maxHealth or maxHealth <= 0 then
		maxHealth = Config.TestRange.TargetHealth
		model:SetAttribute(Attributes.TargetMaxHealth, maxHealth)
	end
	local health = numberAttribute(model, Attributes.TargetHealth)
	if not health or health <= 0 or health > (maxHealth :: number) then
		model:SetAttribute(Attributes.TargetHealth, maxHealth)
	end

	local existingId = model:GetAttribute(Attributes.TargetId)
	local id: string
	if
		type(existingId) == "string"
		and existingId ~= ""
		and #existingId <= TARGET_ID_LENGTH
		and targetsById[existingId] == nil
		and WalkerRegistry.Get(existingId) == nil
	then
		id = existingId
	else
		id = nextTargetId()
		model:SetAttribute(Attributes.TargetId, id)
	end

	local entry: TargetEntry = {
		Id = id,
		Model = model,
		Alive = true,
		Saved = {},
		Maid = Maid.new(),
	}
	targetsById[entry.Id] = entry
	targetsByModel[model] = entry
	entry.Maid:Add(model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(Workspace) then
			unregisterTarget(entry)
		end
	end))
	if not model:HasTag(TARGET_TAG) then
		model:AddTag(TARGET_TAG)
	end
end

-- True for registered (training / practice) targets, by id or model. Walkers are not
-- training targets.
function Combat.IsTrainingTarget(target: any): boolean
	if type(target) == "string" then
		local entry = targetsById[target]
		return entry ~= nil
	end
	if typeof(target) == "Instance" then
		local instance = target :: Instance
		return instance:IsA("Model") and targetsByModel[instance :: Model] ~= nil
	end
	return false
end

------------------------------------------------------------------------------
-- Lock validation
------------------------------------------------------------------------------
type LockInfo = { Position: Vector3, Velocity: Vector3, Model: Model, Record: WalkerRecord? }

local losParams = RaycastParams.new()
losParams.FilterType = Enum.RaycastFilterType.Exclude
losParams.IgnoreWater = true

local function hasLineOfSight(record: WalkerRecord, from: Vector3, info: LockInfo): boolean
	local filter: { Instance } = { record.Model }
	local pilot = record.Pilot
	if pilot and pilot.Character then
		table.insert(filter, pilot.Character)
	end
	losParams.FilterDescendantsInstances = filter
	local result = Workspace:Raycast(from, info.Position - from, losParams)
	if not result then
		return true
	end
	local hit = result.Instance
	if hit:IsDescendantOf(info.Model) then
		return true
	end
	local targetRecord = info.Record
	if targetRecord then
		local targetPilot = targetRecord.Pilot
		local character = targetPilot and targetPilot.Character
		if character and hit:IsDescendantOf(character) then
			return true
		end
	end
	return (result.Position - info.Position).Magnitude <= LOS_END_SLACK
end

local function resolveLockTarget(record: WalkerRecord, id: string): (LockInfo?, string?)
	local entry = targetsById[id]
	if entry then
		local primary = entry.Model.PrimaryPart
		if not entry.Alive or not primary or not entry.Model:IsDescendantOf(Workspace) then
			return nil, "TARGET DESTROYED"
		end
		local health = numberAttribute(entry.Model, Attributes.TargetHealth) or 0
		if health <= 0 then
			return nil, "TARGET DESTROYED"
		end
		return { Position = primary.Position, Velocity = primary.AssemblyLinearVelocity, Model = entry.Model, Record = nil }, nil
	end
	local other = WalkerRegistry.Get(id)
	if other then
		if other == record then
			return nil, "INVALID TARGET"
		end
		if other.Power == "DESTROYED" or other.Power == "STORED" then
			return nil, "TARGET DESTROYED"
		end
		return {
			Position = other.Root.Position,
			Velocity = other.Root.AssemblyLinearVelocity,
			Model = other.Model,
			Record = other,
		}, nil
	end
	return nil, "TARGET NOT FOUND"
end

local function validateLock(record: WalkerRecord, targetId: any): (LockInfo?, string?)
	local id = Guard.String(targetId, TARGET_ID_LENGTH)
	if not id then
		return nil, "INVALID TARGET"
	end
	if record.Power ~= "OPERATIONAL" then
		return nil, "TARGETING OFFLINE"
	end
	if not record.Effects.TargetingOnline then
		return nil, "TARGETING SYSTEM FAILURE"
	end
	local info, reason = resolveLockTarget(record, id)
	if not info then
		return nil, reason
	end
	local range = Config.Targeting.Range * LOCK_RANGE_SLACK
	if record.OpMode == "Recon" then
		range *= Config.Targeting.ReconRangeMultiplier
	end
	local gun = gunPivot(record)
	local ok, geometryReason = Ballistics.CheckLockGeometry(gun, info.Position, range, LOCK_LIMITS)
	if not ok then
		return nil, geometryReason
	end
	if not hasLineOfSight(record, gun.Position, info) then
		return nil, "NO LINE OF SIGHT"
	end
	return info, nil
end

-- Target (training target id or another walker's WalkerId) exists and is alive, is in
-- targeting range (extended in Recon), inside the gun's reachable cone in front of
-- the hull, and in line of sight.
function Combat.ValidateLock(record: WalkerRecord, targetId: string): (boolean, string?)
	local info, reason = validateLock(record, targetId)
	return info ~= nil, reason
end

------------------------------------------------------------------------------
-- Projectiles
------------------------------------------------------------------------------
type Projectile = {
	Id: number,
	Shooter: Player?,
	ShooterRecord: WalkerRecord?,
	Position: Vector3,
	Direction: Vector3,
	Traveled: number,
	Params: RaycastParams,
	DamageAllowed: boolean,
	Cancelled: boolean,
}

local active: { Projectile } = {}
local pool: { Projectile } = {}
local shotCounter = 0
local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Include

local function acquireProjectile(): Projectile
	local projectile = table.remove(pool)
	if projectile then
		return projectile
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = false
	return {
		Id = 0,
		Shooter = nil,
		ShooterRecord = nil,
		Position = Vector3.zero,
		Direction = Vector3.zAxis,
		Traveled = 0,
		Params = params,
		DamageAllowed = true,
		Cancelled = false,
	}
end

local function releaseProjectile(projectile: Projectile)
	projectile.Shooter = nil
	projectile.ShooterRecord = nil
	projectile.Params.FilterDescendantsInstances = {}
	table.insert(pool, projectile)
end

local function impact(projectile: Projectile, position: Vector3, normal: Vector3, kind: string, extra: { [string]: any }?)
	local data: { [string]: any } = { ShotId = projectile.Id, Position = position, Normal = normal, Kind = kind }
	if extra then
		for key, value in extra do
			data[key] = value
		end
	end
	broadcast("Impact", data)
end

-- Damages a walker (direct hit, shield hit or pilot hit). Returns the damage applied.
local function damageWalker(projectile: Projectile, record: WalkerRecord, component: string, amount: number, kind: string, position: Vector3): number
	if not projectile.DamageAllowed or record.Power == "DESTROYED" or not modeAllowsDamage(record) then
		return 0
	end
	local controller = services.VehicleController
	if not controller then
		return 0
	end
	local energyBefore = record.Shield.Energy
	local applied = controller.ApplyDamage(record, component, amount, { Player = projectile.Shooter, Kind = kind, Position = position })
	local appliedNumber = if type(applied) == "number" then applied else 0
	local absorbed = record.Shield.Energy < energyBefore - 1e-6
	if appliedNumber > 0 or absorbed then
		Combat.Events.Hit:Fire(record, record.Model, projectile.Shooter, appliedNumber, component)
	end
	return appliedNumber
end

local function splash(projectile: Projectile, position: Vector3, direct: WalkerRecord?)
	if not projectile.DamageAllowed or Config.Weapon.SplashRadius <= 0 or Config.Weapon.SplashFraction <= 0 then
		return
	end
	local amount = Config.Weapon.Damage * Config.Weapon.SplashFraction
	for _, record in table.clone(walkers) do
		if record ~= projectile.ShooterRecord and record ~= direct and record.Power ~= "DESTROYED" then
			if (record.Root.Position - position).Magnitude <= SPLASH_PREFILTER then
				local localPoint = modelFrame(record):PointToObjectSpace(position)
				local component = Ballistics.SplashComponent(localPoint, rigScale(record), Config.Weapon.SplashRadius)
				if component then
					damageWalker(projectile, record, component, amount, "Splash", position)
				end
			end
		end
	end
end

local function hitWalker(projectile: Projectile, record: WalkerRecord, component: string, position: Vector3, normal: Vector3)
	local shielded = record.Shield.Active
	damageWalker(projectile, record, component, Config.Weapon.Damage, "Bolt", position)
	impact(projectile, position, normal, if shielded then "Shield" else "Armor", { WalkerId = record.Id, Component = component })
	splash(projectile, position, record)
end

local function hitTarget(projectile: Projectile, entry: TargetEntry, position: Vector3, normal: Vector3)
	impact(projectile, position, normal, "Target", { TargetId = entry.Id })
	if not entry.Alive then
		return
	end
	local health = numberAttribute(entry.Model, Attributes.TargetHealth) or 0
	local remaining = math.max(0, health - Config.Weapon.Damage)
	entry.Model:SetAttribute(Attributes.TargetHealth, remaining)
	if health - remaining > 0 then
		Combat.Events.Hit:Fire(nil, entry.Model, projectile.Shooter, health - remaining, nil)
	end
	if remaining <= 0 then
		destroyTarget(entry, projectile.Shooter)
	end
	splash(projectile, position, nil)
end

local function hitCharacter(projectile: Projectile, character: Model, result: RaycastResult)
	local position, normal = result.Position, result.Normal
	local victim = Players:GetPlayerFromCharacter(character)
	if victim then
		-- A seated pilot is protected by the cockpit: the hit lands on their walker.
		local piloted = WalkerRegistry.ByPilot(victim)
		if piloted and piloted ~= projectile.ShooterRecord then
			hitWalker(projectile, piloted, "Cockpit", position, normal)
			return
		end
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.Health > 0 and projectile.DamageAllowed then
		humanoid:TakeDamage(CHARACTER_DAMAGE)
		Combat.Events.Hit:Fire(nil, character, projectile.Shooter, CHARACTER_DAMAGE, nil)
	end
	impact(projectile, position, normal, "World", { Material = result.Material.Name })
	splash(projectile, position, nil)
end

local function resolveRaycastHit(projectile: Projectile, result: RaycastResult)
	local part = result.Instance
	local position, normal = result.Position, result.Normal
	local record = WalkerRegistry.FromPart(part)
	if record then
		if record == projectile.ShooterRecord then
			return
		end
		hitWalker(projectile, record, componentForPart(record, part), position, normal)
		return
	end
	local entry = targetFromPart(part)
	if entry then
		hitTarget(projectile, entry, position, normal)
		return
	end
	local character = characterFromPart(part)
	if character then
		hitCharacter(projectile, character, result)
		return
	end
	-- World: impact only, map parts are never damaged or destroyed.
	impact(projectile, position, normal, "World", { Material = result.Material.Name })
	splash(projectile, position, nil)
end

-- A bolt entering an active shield bubble: the shield takes the hit; probe inside the
-- bubble for the component the bolt was heading for (Body when it would miss).
local function resolveShieldHit(projectile: Projectile, record: WalkerRecord, position: Vector3, center: Vector3, radius: number)
	local component = "Body"
	local include: { Instance } = {}
	local pieces = record.Model:FindFirstChild("Pieces")
	local cockpit = record.Model:FindFirstChild("Cockpit")
	if pieces then
		table.insert(include, pieces)
	end
	if cockpit then
		table.insert(include, cockpit)
	end
	if #include > 0 then
		probeParams.FilterDescendantsInstances = include
		local probe = Workspace:Raycast(position, projectile.Direction * radius * SHIELD_PROBE_FACTOR, probeParams)
		if probe then
			component = componentForPart(record, probe.Instance)
		end
	end
	local normal = position - center
	normal = if normal.Magnitude > 1e-6 then normal.Unit else -projectile.Direction
	hitWalker(projectile, record, component, position, normal)
end

-- Advances one projectile. Returns true when it is finished (hit or out of range).
local function advance(projectile: Projectile, dt: number): boolean
	if projectile.Cancelled then
		return true
	end
	local length, expired = Ballistics.StepLength(Config.Weapon.ProjectileSpeed, dt, projectile.Traveled, Config.Weapon.Range)
	if length <= 0 then
		return expired
	end
	local p0 = projectile.Position
	local delta = projectile.Direction * length
	local p1 = p0 + delta

	-- Earliest active shield bubble the segment enters.
	local shieldRecord: WalkerRecord? = nil
	local shieldT = math.huge
	local shieldCenter, shieldRadius = Vector3.zero, 0
	for _, record in walkers do
		if record ~= projectile.ShooterRecord and record.Shield.Active and record.Power ~= "DESTROYED" then
			local bubble = record.Rig.ShieldBubble
			if bubble and bubble.Parent then
				local radius = bubble.Size.X * 0.5
				local t = Ballistics.SegmentSphereEntry(p0, p1, bubble.Position, radius)
				if t and t < shieldT then
					shieldRecord, shieldT = record, t
					shieldCenter, shieldRadius = bubble.Position, radius
				end
			end
		end
	end

	local result = Workspace:Raycast(p0, delta, projectile.Params)
	if shieldRecord and (result == nil or shieldT * length <= result.Distance) then
		resolveShieldHit(projectile, shieldRecord, p0 + delta * shieldT, shieldCenter, shieldRadius)
		return true
	end
	if result then
		resolveRaycastHit(projectile, result)
		return true
	end
	projectile.Position = p1
	projectile.Traveled += length
	return expired
end

local function stepProjectiles(dt: number)
	local index = 1
	while index <= #active do
		local projectile = active[index]
		local ok, finished = pcall(advance, projectile, dt)
		if not ok then
			warn("[Combat] projectile step failed: " .. tostring(finished))
			finished = true
		end
		if finished then
			active[index] = active[#active]
			active[#active] = nil
			releaseProjectile(projectile)
		else
			index += 1
		end
	end
end

local function spawnProjectile(shooter: Player, record: WalkerRecord, origin: Vector3, direction: Vector3)
	local projectile = acquireProjectile()
	shotCounter += 1
	projectile.Id = shotCounter
	projectile.Shooter = shooter
	projectile.ShooterRecord = record
	projectile.Position = origin
	projectile.Direction = direction
	projectile.Traveled = 0
	projectile.Cancelled = false
	projectile.DamageAllowed = modeAllowsDamage(record)
	local filter = table.clone(roots)
	table.insert(filter, record.Model)
	if shooter.Character then
		table.insert(filter, shooter.Character)
	end
	projectile.Params.FilterDescendantsInstances = filter
	table.insert(active, projectile)
	broadcast("Bolt", {
		WalkerId = record.Id,
		Origin = origin,
		Direction = direction,
		Speed = Config.Weapon.ProjectileSpeed,
		Range = Config.Weapon.Range,
		ShotId = projectile.Id,
		ShooterUserId = shooter.UserId,
	})
end

------------------------------------------------------------------------------
-- Firing
------------------------------------------------------------------------------
local function jam(player: Player, record: WalkerRecord, at: number)
	local untilTime = at + Config.Weapon.MalfunctionTime
	record.WeaponJammedUntil = untilTime
	record.Model:SetAttribute(Attributes.WeaponJammedUntil, untilTime)
	broadcast("Jammed", { WalkerId = record.Id, Until = untilTime })
	notify(player, "WEAPON MALFUNCTION - JAMMED", "Warning")
end

-- Fire command from the pilot. args = { AimPoint: Vector3, LockTargetId: string? }.
function Combat.Fire(player: Player, record: WalkerRecord, args: any): (boolean, string?)
	if record.Pilot ~= player then
		return false, "NOT THE PILOT"
	end
	if record.Power ~= "OPERATIONAL" then
		return false, "WEAPONS OFFLINE"
	end
	local rules = MissionRules.ModeRules(record.OpMode)
	if not rules or not rules.Weapons then
		return false, "WEAPONS SAFE IN " .. string.upper(record.OpMode) .. " MODE"
	end
	if not record.Effects.WeaponOnline then
		return false, "WEAPON SYSTEM OFFLINE"
	end
	local time = now()
	if time < record.WeaponJammedUntil then
		return false, "WEAPON JAMMED"
	end
	if not HeatModel.CanFire(record.Heat) then
		return false, "WEAPON OVERHEATED"
	end
	local ready, nextLast = Ballistics.FireGate(time, record.LastFireAt, Config.Weapon.FireInterval, FIRE_JITTER)
	if not ready then
		return false, "WEAPON CYCLING"
	end
	local payload = Guard.Table(args, 8)
	local aimPoint = payload and Guard.Vector3(payload.AimPoint)
	if not payload or not aimPoint then
		return false, "INVALID AIM"
	end
	if #active >= MAX_PROJECTILES then
		return false, "WEAPON SYSTEM BUSY"
	end

	-- Real muzzle: gun pivot rotated by the walker's current aim, offset to the muzzle anchor.
	local gun = gunPivot(record)
	local origin = Ballistics.MuzzlePosition(gun, record.AimYaw, record.AimPitch, muzzleOffset(record))
	local wanted = aimPoint - origin
	if wanted.Magnitude < MIN_AIM_DISTANCE then
		wanted = gun:VectorToWorldSpace(Ballistics.LocalDirection(record.AimYaw, record.AimPitch))
	end
	local direction = Ballistics.ClampWorldDirection(gun, wanted, FIRE_LIMITS)

	-- Lock assist: steer towards a validated lock (with lead) when it is inside the assist cone.
	if payload.LockTargetId ~= nil then
		local info = validateLock(record, payload.LockTargetId)
		if info then
			local lead = Ballistics.LeadPoint(origin, info.Position, info.Velocity, Config.Weapon.ProjectileSpeed)
			local toTarget = lead - origin
			if Ballistics.AngleBetween(direction, toTarget) <= math.rad(Config.Weapon.LockAssistCone) then
				direction = Ballistics.ClampWorldDirection(gun, toTarget, FIRE_LIMITS)
			end
		end
	end

	record.LastFireAt = nextLast

	-- Damaged weapons can malfunction on the trigger pull.
	local chance = record.Effects.WeaponMalfunctionChance
	if chance > 0 and rng:NextNumber() < chance then
		jam(player, record, time)
		return false, "WEAPON MALFUNCTION"
	end

	local overheated = HeatModel.AddShot(record.Heat, record.Effects.WeaponHeatMultiplier)
	record.Model:SetAttribute(Attributes.Heat, record.Heat.Heat)
	if overheated then
		record.Model:SetAttribute(Attributes.Overheated, true)
		notify(player, "WEAPON OVERHEATED - COOLING DOWN", "Warning")
	end
	record.ShotsFired += 1
	record.Model:SetAttribute(Attributes.ShotsFired, record.ShotsFired)

	spawnProjectile(player, record, origin, direction)
	Combat.Events.Fired:Fire(record, player)
	return true, nil
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------
function Combat.Init(registry: ServiceTable)
	services = registry
end

function Combat.Start()
	local folder = Remotes.InitServer()
	local remote = folder:FindFirstChild(Remotes.Fx)
	if remote and remote:IsA("RemoteEvent") then
		fxRemote = remote
	else
		warn("[Combat] WalkerFx remote missing; combat effects will not be broadcast")
	end

	for _, record in WalkerRegistry.All() do
		trackWalker(record)
	end
	local added = WalkerRegistry.Added:Connect(trackWalker)
	local removed = WalkerRegistry.Removed:Connect(function(record: WalkerRecord)
		untrackWalker(record)
		for _, projectile in active do
			if projectile.ShooterRecord == record then
				projectile.ShooterRecord = nil
			end
		end
	end)
	maid:Add(function()
		added:Disconnect()
		removed:Disconnect()
	end)

	for _, instance in CollectionService:GetTagged(TARGET_TAG) do
		if instance:IsA("Model") then
			Combat.RegisterTarget(instance)
		end
	end
	maid:Add(CollectionService:GetInstanceAddedSignal(TARGET_TAG):Connect(function(instance: Instance)
		if instance:IsA("Model") then
			Combat.RegisterTarget(instance)
		end
	end))
	maid:Add(CollectionService:GetInstanceRemovedSignal(TARGET_TAG):Connect(function(instance: Instance)
		if instance:IsA("Model") then
			local entry = targetsByModel[instance]
			if entry then
				unregisterTarget(entry)
			end
		end
	end))

	maid:Add(Players.PlayerRemoving:Connect(function(player: Player)
		for _, projectile in active do
			if projectile.Shooter == player then
				projectile.Cancelled = true
			end
		end
	end))

	maid:Add(RunService.Heartbeat:Connect(stepProjectiles))
end

return Combat
