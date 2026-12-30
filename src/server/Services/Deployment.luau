--!strict
-- Deployment pads, deploy / store requests, duplicate prevention, cooldowns
-- and wreck cleanup. A player owns at most one walker at a time.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Attributes = require(Shared.Attributes)
local VehicleState = require(Shared.State.VehicleState)

local Server = script.Parent.Parent
local Types = require(Server.Types)

type WalkerRecord = Types.WalkerRecord
export type PadInfo = { Id: string, Name: string, Position: Vector3, Clear: boolean }

local Deployment = {}

local services: { [string]: any } = {}
local cooldownUntil: { [number]: number } = {} -- by UserId
local lastAwardAt: { [number]: number } = {}
local busy: { [number]: boolean } = {}

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function padParts(): { BasePart }
	local out: { BasePart } = {}
	for _, pad in CollectionService:GetTagged(Config.Deployment.PadTag) do
		if pad:IsA("BasePart") and pad:IsDescendantOf(Workspace) then
			table.insert(out, pad)
		end
	end
	table.sort(out, function(a: BasePart, b: BasePart): boolean
		return a:GetFullName() < b:GetFullName()
	end)
	return out
end

local function padId(pad: BasePart): string
	local id = pad:GetAttribute("PadId")
	return if type(id) == "string" and id ~= "" then id else pad.Name
end

local function padName(pad: BasePart): string
	local name = pad:GetAttribute("PadName")
	return if type(name) == "string" and name ~= "" then name else string.upper(pad.Name)
end

local function padTop(pad: BasePart): Vector3
	return pad.Position + Vector3.new(0, pad.Size.Y / 2, 0)
end

local function padClear(pad: BasePart): boolean
	local top = padTop(pad)
	local registry = services.WalkerRegistry
	for _, record in registry.All() do
		local p = record.Root.Position
		if Vector3.new(p.X - top.X, 0, p.Z - top.Z).Magnitude < Config.Deployment.PadClearRadius then
			return false
		end
	end
	return true
end

function Deployment.Pads(): { PadInfo }
	local out: { PadInfo } = {}
	for _, pad in padParts() do
		table.insert(out, { Id = padId(pad), Name = padName(pad), Position = padTop(pad), Clear = padClear(pad) })
	end
	return out
end

local function characterPosition(player: Player): Vector3?
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return root.Position
	end
	return nil
end

local function choosePad(position: Vector3, requested: string?): (BasePart?, string?)
	local best: BasePart? = nil
	local bestDistance = math.huge
	for _, pad in padParts() do
		if requested == nil or padId(pad) == requested then
			local distance = (padTop(pad) - position).Magnitude
			if requested ~= nil then
				if distance > Config.Deployment.MaxDeployDistance then
					return nil, "MOVE CLOSER TO " .. padName(pad)
				end
				if not padClear(pad) then
					return nil, padName(pad) .. " IS OCCUPIED"
				end
				return pad, nil
			end
			if distance <= Config.Deployment.MaxDeployDistance and padClear(pad) and distance < bestDistance then
				best = pad
				bestDistance = distance
			end
		end
	end
	if requested ~= nil then
		return nil, "UNKNOWN DEPLOYMENT PAD"
	end
	if not best then
		return nil, "NO CLEAR DEPLOYMENT PAD WITHIN " .. Config.Deployment.MaxDeployDistance .. " STUDS"
	end
	return best, nil
end

local function notify(player: Player, text: string, level: string)
	local vehicle = services.VehicleController
	if vehicle then
		vehicle.Notify(player, text, level)
	end
end

function Deployment.Deploy(player: Player, requestedPad: string?): (boolean, string?)
	local userId = player.UserId
	if busy[userId] then
		return false, "REQUEST IN PROGRESS"
	end
	local registry = services.WalkerRegistry
	local existing = registry.ByOwner(userId)
	if existing then
		if existing.Power == "DESTROYED" then
			return false, "WRECK RECOVERY IN PROGRESS"
		end
		return false, "YOU ALREADY HAVE A DEPLOYED WALKER"
	end
	local t = now()
	local waitUntil = cooldownUntil[userId] or 0
	if t < waitUntil then
		return false, string.format("REDEPLOY AVAILABLE IN %dS", math.ceil(waitUntil - t))
	end
	local position = characterPosition(player)
	if not position then
		return false, "PILOT UNAVAILABLE"
	end
	local pad, reason = choosePad(position, requestedPad)
	if not pad then
		return false, reason
	end
	busy[userId] = true
	local ok, result = pcall(function()
		local top = padTop(pad)
		local look = pad.CFrame.LookVector
		local flat = Vector3.new(look.X, 0, look.Z)
		local yaw = if flat.Magnitude > 1e-3 then math.atan2(-flat.X, -flat.Z) else 0
		local record = services.WalkerFactory.Create(player, CFrame.new(top) * CFrame.Angles(0, yaw, 0))
		services.VehicleController.SetPower(record, "DEPLOYING")
		return record
	end)
	busy[userId] = nil
	if not ok then
		warn("[Walker] Deploy failed for " .. player.Name .. ": " .. tostring(result))
		return false, "DEPLOYMENT FAILED"
	end
	local record = result :: WalkerRecord
	player:SetAttribute(Attributes.PlayerWalkerId, record.Id)
	cooldownUntil[userId] = t + Config.Deployment.RedeployCooldown
	notify(player, "DEPLOYING AT " .. padName(pad), "Info")
	task.delay(Config.Deployment.DeployTime, function()
		if record.Power == "DEPLOYING" and record.Model.Parent then
			services.VehicleController.SetPower(record, "STANDBY")
			notify(player, "WALKER READY - BOARD AT THE COCKPIT", "Success")
		end
	end)
	local stats = services.Stats
	if stats then
		stats.Add(player, "Deployments", 1)
		local last = lastAwardAt[userId] or -math.huge
		if t - last >= Config.Progression.DeploymentAwardCooldown then
			lastAwardAt[userId] = t
			stats.Award(player, "Deployment", nil)
		end
		stats.Activity(player, "Deployed " .. record.Designation .. " at " .. padName(pad))
	end
	return true, nil
end

local function removeRecord(record: WalkerRecord)
	local owner = record.Owner
	services.WalkerFactory.Remove(record)
	if owner and owner.Parent == Players then
		owner:SetAttribute(Attributes.PlayerWalkerId, "")
	end
end

function Deployment.Store(player: Player): (boolean, string?)
	local registry = services.WalkerRegistry
	local record: WalkerRecord? = registry.ByOwner(player.UserId)
	if not record then
		return false, "NO DEPLOYED WALKER"
	end
	local r = record :: WalkerRecord
	if r.Power == "STOWING" then
		return false, "STOWING IN PROGRESS"
	end
	if not VehicleState.CanStore(r.Power) then
		return false, "SHUT DOWN THE ENGINE BEFORE STORING"
	end
	local vehicle = services.VehicleController
	if r.Pilot then
		if r.Pilot ~= player then
			return false, "COCKPIT OCCUPIED"
		end
		vehicle.Unboard(r, nil)
	end
	if r.Power == "DESTROYED" then
		vehicle.SetPower(r, "STORED")
		removeRecord(r)
		return true, nil
	end
	vehicle.SetPower(r, "STOWING")
	notify(player, "STOWING WALKER", "Info")
	task.delay(Config.Deployment.StowTime, function()
		if r.Power == "STOWING" then
			vehicle.SetPower(r, "STORED")
			removeRecord(r)
			if player.Parent == Players then
				notify(player, "WALKER STORED", "Success")
			end
		end
	end)
	return true, nil
end

function Deployment.Init(registry: { [string]: any })
	services = registry
end

function Deployment.Start()
	local vehicle = services.VehicleController
	vehicle.Events.Destroyed:Connect(function(record: WalkerRecord)
		cooldownUntil[record.OwnerUserId] = now() + Config.Deployment.DestroyedRedeployCooldown
		task.delay(Config.Deployment.WreckLifetime, function()
			if record.Power == "DESTROYED" and record.Model.Parent then
				vehicle.SetPower(record, "STORED")
				removeRecord(record)
			end
		end)
	end)
	Players.PlayerAdded:Connect(function(player)
		player:SetAttribute(Attributes.PlayerWalkerId, "")
	end)
	for _, player in Players:GetPlayers() do
		player:SetAttribute(Attributes.PlayerWalkerId, "")
	end
	Players.PlayerRemoving:Connect(function(player)
		local record = services.WalkerRegistry.ByOwner(player.UserId)
		if record then
			removeRecord(record)
		end
		busy[player.UserId] = nil
	end)
end

return Deployment
