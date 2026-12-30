--!strict
-- Hull cannon for the walker this player pilots: aims the gun at the point
-- under the crosshair (or the cursor), within the gun's mechanical limits,
-- streams the aim to the server, and fires while the fire input is held.
-- The server owns cadence, heat, jams, operation-mode rules and damage
-- (Combat.Fire); this only avoids sending shots that would obviously be
-- refused and gives instant feedback when they are.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))
local HeatModel = require(Shared:WaitForChild("Sim"):WaitForChild("HeatModel"))
local Manifest = require(Shared:WaitForChild("Rig"):WaitForChild("RigManifest"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local GunMath = require(script.Parent:WaitForChild("Weapon"):WaitForChild("GunMath"))

local WeaponController = {}
WeaponController.Fired = Signal.new() -- local shot request accepted for sending
WeaponController.Refused = Signal.new() -- (reason)

export type Aim = { GunYaw: number, GunPitch: number, AimPoint: Vector3?, InLimits: boolean, Limited: boolean, GunPoint: Vector3? }

local controllers: { [string]: any } = {}
local limits = GunMath.Limits(Config.Rig.GunYawLimit, Config.Rig.GunPitchUp, Config.Rig.GunPitchDown)
local aim: Aim = { GunYaw = 0, GunPitch = 0, AimPoint = nil, InLimits = true, Limited = false, GunPoint = nil }
local lastShot = 0
local lastRefusal = 0
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local AIM_DISTANCE = Config.Weapon.Range

local function numberAttr(model: Model, name: string, default: number): number
	local v = model:GetAttribute(name)
	return if type(v) == "number" and v == v then v else default
end

local function refuse(reason: string)
	if os.clock() - lastRefusal < 0.8 then
		return
	end
	lastRefusal = os.clock()
	WeaponController.Refused:Fire(reason)
	Net.Notify:Fire("Notice", { Text = reason, Level = "Warning", Local = true })
end

-- Local pre-check mirroring Combat.Fire's refusals that the client can see.
local function blocked(model: Model): string?
	if model:GetAttribute(Attributes.PowerState) ~= "OPERATIONAL" then
		return "WEAPONS OFFLINE"
	end
	local opMode = model:GetAttribute(Attributes.OpMode)
	local rules = if type(opMode) == "string" then (Config.OpModes :: any)[opMode] else nil
	if type(rules) == "table" and rules.Weapons == false then
		return "WEAPONS SAFE IN " .. string.upper(tostring(opMode)) .. " MODE"
	end
	local hp = model:GetAttribute(Attributes.Health("Weapon"))
	if type(hp) == "number" and hp <= 0 then
		return "WEAPON SYSTEM OFFLINE"
	end
	if numberAttr(model, Attributes.WeaponJammedUntil, 0) > Workspace:GetServerTimeNow() then
		return "WEAPON JAMMED"
	end
	if not HeatModel.CanFire({
		Heat = numberAttr(model, Attributes.Heat, 0),
		Overheated = model:GetAttribute(Attributes.Overheated) == true,
	}) then
		return "WEAPON OVERHEATED"
	end
	return nil
end

local function updateAim(model: Model)
	local root = model:FindFirstChild("Root")
	local camera = controllers.CameraController
	if not root or not root:IsA("BasePart") or not camera then
		return
	end
	local ray: Ray = camera.AimRay()
	local filter: { Instance } = { model }
	local fx = Workspace:FindFirstChild("WalkerFx")
	if fx then
		table.insert(filter, fx)
	end
	rayParams.FilterDescendantsInstances = filter
	local result = Workspace:Raycast(ray.Origin, ray.Direction * AIM_DISTANCE, rayParams)
	local point = if result then result.Position else ray.Origin + ray.Direction * AIM_DISTANCE

	-- A full lock aims at the target itself.
	local targeting = controllers.TargetingController
	if targeting and targeting.LockedTargetId() then
		local target = targeting.Target()
		if target then
			point = target.Position
		end
	end

	local scale = numberAttr(model, "RigScale", 1)
	local hull = GunMath.HullFrame(root.CFrame, Config.Rig.RootOffset * scale)
	local yaw, pitch = GunMath.Solve(hull, Manifest.Segments.Gun.Pivot * scale, point)
	local cy, cp, inLimits = GunMath.Clamp(yaw, pitch, limits)
	aim.GunYaw, aim.GunPitch, aim.AimPoint, aim.InLimits, aim.Limited = cy, cp, point, inLimits, not inLimits
	-- Where the gun actually points (the animated gun lags the request while it slews).
	local animator = controllers.WalkerAnimator
	local muzzle = if animator then animator.MuzzleWorldPosition(model) else nil
	local gunCF = if animator then animator.GunWorldCFrame(model) else nil
	if muzzle and gunCF then
		aim.GunPoint = muzzle + gunCF.LookVector * math.max((point - muzzle).Magnitude, 10)
	else
		aim.GunPoint = point
	end
	local id = model:GetAttribute(Attributes.WalkerId)
	if type(id) == "string" then
		Net.Aim(id, cy, cp)
	end
end

local function tryFire(model: Model)
	local now = os.clock()
	if now - lastShot < Config.Weapon.FireInterval then
		return
	end
	local reason = blocked(model)
	if reason then
		refuse(reason)
		return
	end
	local id = model:GetAttribute(Attributes.WalkerId)
	if type(id) ~= "string" or not aim.AimPoint then
		return
	end
	lastShot = now
	-- Send the freshest aim first so the server fires along it.
	Net.Aim(id, aim.GunYaw, aim.GunPitch, true)
	local targeting = controllers.TargetingController
	Net.Command(id, "Fire", {
		AimPoint = aim.AimPoint,
		LockTargetId = if targeting then targeting.LockedTargetId() else nil,
	})
	WeaponController.Fired:Fire()
end

local function step()
	local model = WalkerWatcher.Piloted()
	if not model then
		aim.GunYaw, aim.GunPitch, aim.AimPoint, aim.GunPoint = 0, 0, nil, nil
		return
	end
	if model:GetAttribute(Attributes.PowerState) ~= "OPERATIONAL" then
		aim.GunYaw, aim.GunPitch, aim.AimPoint, aim.GunPoint = 0, 0, nil, nil
		return
	end
	updateAim(model)
	local input = controllers.InputController
	if input and input.Intent().FireHeld then
		local menu: any = controllers.MenuController
		if not (menu and menu.IsOpen and (menu.IsOpen :: any)()) then
			tryFire(model)
		end
	end
end

-- Local gun aim (radians relative to the hull) for the animator.
function WeaponController.Aim(): Aim
	return aim
end

-- 0..1 heat of the piloted walker's gun (server value).
function WeaponController.Heat(): number
	local model = WalkerWatcher.Piloted()
	return if model then math.clamp(numberAttr(model, Attributes.Heat, 0), 0, 1) else 0
end

function WeaponController.Status(): string
	local model = WalkerWatcher.Piloted()
	if not model then
		return "OFFLINE"
	end
	return blocked(model) or "READY"
end

function WeaponController.Init(registry: { [string]: any })
	controllers = registry
end

function WeaponController.Start()
	RunService:BindToRenderStep("WalkerWeapon", Enum.RenderPriority.Camera.Value + 2, step)
end

return WeaponController
