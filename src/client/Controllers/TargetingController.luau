--!strict
-- Target detection and the multi-stage lock for the walker this player pilots
-- (Sim/TargetLock: None -> Detected -> Acquiring -> Locking -> Locked, Lost).
-- Candidates are training targets (Config.Targeting.TargetTag) and other
-- deployed walkers inside targeting range. The lock here drives the interface
-- and is sent with each shot; the server re-validates range, gun limits and
-- line of sight before it steers a shot or counts a lock (Combat.ValidateLock).

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))
local TargetLock = require(Shared:WaitForChild("Sim"):WaitForChild("TargetLock"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local TargetSelect = require(script.Parent:WaitForChild("Targeting"):WaitForChild("TargetSelect"))

local TargetingController = {}
TargetingController.StageChanged = Signal.new() -- (stage, targetKey?)

export type TargetInfo = {
	Key: string,
	Model: Model,
	Position: Vector3,
	Distance: number,
	Name: string,
	Class: string,
	Health: number?,
	MaxHealth: number?,
	IsWalker: boolean,
	Visible: boolean,
}

type Candidate = TargetInfo & { ScreenDist: number, OnScreen: boolean, Screen: Vector2 }

local controllers: { [string]: any } = {}
local lock = TargetLock.new({
	AcquireTime = Config.Targeting.AcquireTime,
	LockTime = Config.Targeting.LockTime,
	LostGrace = Config.Targeting.LostGrace,
	LostDisplayTime = 1.2,
})
local candidates: { [string]: Candidate } = {}
local current: string? = nil
local manual = false
local lastSwitch = 0
local reportedLock: string? = nil
local losCache: { [string]: { At: number, Visible: boolean } } = {}
local losParams = RaycastParams.new()
losParams.FilterType = Enum.RaycastFilterType.Exclude

local LOS_INTERVAL = 0.2

local function numberAttr(model: Instance, name: string): number?
	local v = model:GetAttribute(name)
	return if type(v) == "number" and v == v then v else nil
end

local function targetingOnline(model: Model): boolean
	if model:GetAttribute(Attributes.PowerState) ~= "OPERATIONAL" then
		return false
	end
	local hp = numberAttr(model, Attributes.Health("Targeting"))
	return hp == nil or hp > 0
end

local function lockTimeScale(model: Model): number
	local hp = numberAttr(model, Attributes.Health("Cockpit"))
	local max = numberAttr(model, Attributes.HealthMax("Cockpit")) or (Config.Components.MaxHealth :: any).Cockpit or 100
	if hp and hp / math.max(max, 1) < 0.5 then
		return Config.Targeting.CockpitDamageLockMultiplier
	end
	return 1
end

local function range(model: Model): number
	local r = Config.Targeting.Range
	if model:GetAttribute(Attributes.OpMode) == "Recon" then
		r *= Config.Targeting.ReconRangeMultiplier
	end
	return r
end

local function lineOfSight(own: Model, from: Vector3, key: string, target: Model, position: Vector3): boolean
	local cached = losCache[key]
	local t = os.clock()
	if cached and t - cached.At < LOS_INTERVAL then
		return cached.Visible
	end
	local filter: { Instance } = { own }
	local fx = Workspace:FindFirstChild("WalkerFx")
	if fx then
		table.insert(filter, fx)
	end
	local audioFx = Workspace:FindFirstChild("WalkerAudioFx")
	if audioFx then
		table.insert(filter, audioFx)
	end
	losParams.FilterDescendantsInstances = filter
	local result = Workspace:Raycast(from, position - from, losParams)
	local visible = result == nil or result.Instance:IsDescendantOf(target) or (result.Position - position).Magnitude < 3
	losCache[key] = { At = t, Visible = visible }
	return visible
end

local function gather(own: Model, camera: Camera): { Candidate }
	local root = own:FindFirstChild("Root") :: BasePart?
	if not root then
		return {}
	end
	local origin = root.Position
	local maxRange = range(own)
	local viewport = camera.ViewportSize
	local centre = viewport / 2
	local aimPoint = centre
	local input = controllers.InputController
	if input and input.CursorMode() then
		local uis = game:GetService("UserInputService")
		aimPoint = uis:GetMouseLocation() - Vector2.new(0, game:GetService("GuiService"):GetGuiInset().Y)
	end
	local scanning = (numberAttr(own, Attributes.ScanUntil) or 0) > Workspace:GetServerTimeNow()
	local list: { Candidate } = {}

	local function consider(key: string, model: Model, part: BasePart, isWalker: boolean)
		local position = part.Position
		local distance = (position - origin).Magnitude
		if distance > maxRange then
			return
		end
		local screen, inFront = camera:WorldToViewportPoint(position)
		local point = Vector2.new(screen.X, screen.Y)
		local onScreen = inFront and point.X >= 0 and point.Y >= 0 and point.X <= viewport.X and point.Y <= viewport.Y
		local visible = scanning or lineOfSight(own, origin + Vector3.new(0, 2, 0), key, model, position)
		local name, class
		if isWalker then
			name = tostring(model:GetAttribute(Attributes.Designation) or "WALKER")
			class = tostring(model:GetAttribute(Attributes.PilotDisplayName) or model:GetAttribute(Attributes.Classification) or "WALKER")
		else
			name = tostring(model:GetAttribute(Attributes.TargetName) or model.Name)
			class = tostring(model:GetAttribute(Attributes.TargetClass) or "TARGET")
		end
		local entry: Candidate = {
			Key = key,
			Model = model,
			Position = position,
			Distance = distance,
			Name = name,
			Class = class,
			Health = if isWalker then numberAttr(model, Attributes.Integrity) else numberAttr(model, Attributes.TargetHealth),
			MaxHealth = if isWalker then 1 else numberAttr(model, Attributes.TargetMaxHealth),
			IsWalker = isWalker,
			Visible = visible,
			ScreenDist = TargetSelect.ScreenDistance(point, aimPoint, viewport),
			OnScreen = onScreen,
			Screen = point,
		}
		table.insert(list, entry)
	end

	for _, inst in CollectionService:GetTagged(Config.Targeting.TargetTag) do
		if inst:IsA("Model") and inst:IsDescendantOf(Workspace) then
			local id = inst:GetAttribute(Attributes.TargetId)
			local part = inst.PrimaryPart
			local hp = numberAttr(inst, Attributes.TargetHealth)
			if type(id) == "string" and part and (hp == nil or hp > 0) then
				consider(id, inst, part, false)
			end
		end
	end
	for _, model in WalkerWatcher.All() do
		if model ~= own and model.Parent then
			local id = model:GetAttribute(Attributes.WalkerId)
			local power = model:GetAttribute(Attributes.PowerState)
			local part = model:FindFirstChild("Root")
			if type(id) == "string" and part and part:IsA("BasePart") and power ~= "DESTROYED" and power ~= "STORED" then
				consider(id, model, part, true)
			end
		end
	end
	return list
end

local function setStage(stage: string?)
	if stage then
		TargetingController.StageChanged:Fire(stage, lock.Target)
	end
end

local function reset()
	lock:Reset()
	current = nil
	manual = false
	reportedLock = nil
	table.clear(candidates)
	setStage("None")
end

local function step(dt: number)
	local own = WalkerWatcher.Piloted()
	local camera = Workspace.CurrentCamera
	if not own or not camera then
		if lock.Stage ~= "None" or next(candidates) then
			reset()
		end
		return
	end
	local available = targetingOnline(own)
	local list = if available then gather(own, camera) else {}
	table.clear(candidates)
	local entries: { TargetSelect.Entry } = {}
	for _, c in list do
		candidates[c.Key] = c
		table.insert(entries, { Key = c.Key, ScreenDist = c.ScreenDist, OnScreen = c.OnScreen, Visible = c.Visible, Distance = c.Distance })
	end
	local attempting = lock.Stage == "Acquiring" or lock.Stage == "Locking" or lock.Stage == "Locked"
	local chosen, inCone = TargetSelect.Choose(entries, current, {
		ScreenRadius = Config.Targeting.ScreenRadius,
		StickyRadius = Config.Targeting.StickyRadius,
		Manual = manual,
		Attempting = attempting,
	}, range(own))
	if chosen ~= current then
		manual = false
	end
	current = chosen

	local input = controllers.InputController
	local lockHeld = false
	if input then
		local intent = input.Intent()
		lockHeld = intent.LockHeld
	end
	-- Cockpit damage slows locking: scale the step instead of the parameters.
	local stage = lock:Update(dt / lockTimeScale(own), {
		Candidate = current,
		CandidateInCone = inCone,
		LockHeld = lockHeld,
		Available = available,
	})
	setStage(stage)
	if lock.Stage == "Locked" and lock.Target and reportedLock ~= lock.Target then
		reportedLock = lock.Target
		local id = own:GetAttribute(Attributes.WalkerId)
		if type(id) == "string" then
			Net.Command(id, "LockAchieved", { TargetId = lock.Target })
		end
	elseif lock.Stage ~= "Locked" then
		reportedLock = nil
	end
end

local function switchTarget()
	local own = WalkerWatcher.Piloted()
	if not own or os.clock() - lastSwitch < Config.Targeting.SwitchCooldown then
		return
	end
	lastSwitch = os.clock()
	local entries: { TargetSelect.Entry } = {}
	for _, c in candidates do
		table.insert(entries, { Key = c.Key, ScreenDist = c.ScreenDist, OnScreen = c.OnScreen, Visible = c.Visible, Distance = c.Distance })
	end
	local nextKey = TargetSelect.Next(entries, current, range(own))
	if nextKey and nextKey ~= current then
		current = nextKey
		manual = true
		lock:Reset()
		setStage("None")
	end
end

-- Current lock stage ("None" | "Detected" | "Acquiring" | "Locking" | "Locked" | "Lost").
function TargetingController.LockStage(): string
	return lock.Stage
end

function TargetingController.LockProgress(): number
	return lock.LockProgress
end

-- The current candidate / locked target, or nil.
function TargetingController.Target(): TargetInfo?
	local key = lock.Target or current
	local c = if key then candidates[key] else nil
	return c
end

-- Snapshot for the interface (Ui/Flight/Api.TargetState).
function TargetingController.State(): { [string]: any }
	local info = TargetingController.Target()
	local key = lock.Target or current
	local c = if key then candidates[key] else nil
	return {
		Stage = lock.Stage,
		Target = if info then info.Model else nil,
		TargetId = key,
		Progress = lock.Progress,
		LockProgress = lock.LockProgress,
		Distance = if info then info.Distance else nil,
		Name = if info then info.Name else nil,
		Class = if info then info.Class else nil,
		Health = if info then info.Health else nil,
		MaxHealth = if info then info.MaxHealth else nil,
		ScreenPosition = if c and c.OnScreen then c.Screen else nil,
		Hostile = info ~= nil and info.IsWalker,
	}
end

-- Target id to send with a shot (only while fully locked).
function TargetingController.LockedTargetId(): string?
	return if lock.Stage == "Locked" then lock.Target else nil
end

-- Every target currently in range (for the HUD markers and the radar).
function TargetingController.Contacts(): { TargetInfo }
	local out = {}
	for _, c in candidates do
		table.insert(out, c)
	end
	return out
end

function TargetingController.Init(registry: { [string]: any })
	controllers = registry
end

function TargetingController.Start()
	local input = controllers.InputController
	if input then
		input.Action:Connect(function(name: string)
			if name == "SwitchTarget" then
				switchTarget()
			end
		end)
	end
	WalkerWatcher.PilotChanged:Connect(function()
		reset()
	end)
	RunService.Heartbeat:Connect(step)
end

return TargetingController
