--!strict
-- Operational modes, sensor scans, maintenance-bay repairs and training
-- lessons. Every decision comes from Range/MissionRules and Range/LessonRules;
-- lesson progress only advances from events the server observed itself.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Attributes = require(Shared.Attributes)
local ComponentModel = require(Shared.Sim.ComponentModel)
local Remotes = require(Shared.Net.Remotes)

local Server = script.Parent.Parent
local Types = require(Server.Types)
local MissionRules = require(script.Parent.Range.MissionRules)
local LessonRules = require(script.Parent.Range.LessonRules)

type WalkerRecord = Types.WalkerRecord

local Mission = {}

local services: { [string]: any } = {}
local lessonStates: { [Player]: LessonRules.State } = {}
local notifyRemote: RemoteEvent? = nil
local REPAIR_PUBLISH_INTERVAL = 0.25
local repairTimers: { [WalkerRecord]: number } = {}

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function notify(player: Player?, text: string, level: string)
	local vehicle = services.VehicleController
	if vehicle and player then
		vehicle.Notify(player, text, level)
	end
end

local function labelOf(component: string): string
	return (Config.Components.Labels :: any)[component] or string.upper(component)
end

local function publish(record: WalkerRecord, name: string, value: any)
	record.Model:SetAttribute(name, value)
end

local function isAdmin(player: Player): boolean
	local admin = services.Admin
	return admin ~= nil and admin.IsAdmin(player) == true
end

local function authorised(player: Player, record: WalkerRecord): boolean
	return record.Pilot == player or record.OwnerUserId == player.UserId or isAdmin(player)
end

local function speedOf(record: WalkerRecord): number
	if record.Root.Anchored then
		return 0
	end
	local v = record.Root.AssemblyLinearVelocity
	return Vector3.new(v.X, 0, v.Z).Magnitude
end

------------------------------------------------------------------------------
-- Lessons
------------------------------------------------------------------------------

local function lessonState(player: Player): LessonRules.State
	local state = lessonStates[player]
	if state then
		return state
	end
	local completed: { [string]: boolean } = {}
	local persistence = services.Persistence
	local profile = if persistence then persistence.GetProfile(player) else nil
	if profile and type(profile.Lessons) == "table" then
		for id, done in profile.Lessons do
			if done == true and type(id) == "string" then
				completed[id] = true
			end
		end
	end
	local created = LessonRules.new(completed)
	lessonStates[player] = created
	return created
end

local function lessonEvent(player: Player, event: LessonRules.Event)
	local state = lessonState(player)
	local changes = LessonRules.Apply(state, event)
	for _, change in changes do
		local remote = notifyRemote
		if remote then
			remote:FireClient(player, "Lesson", { Id = change.Id, Progress = change.Progress, Goal = change.Goal, Complete = change.Complete })
		end
		if change.JustCompleted then
			local definition = LessonRules.Get(change.Id)
			local persistence = services.Persistence
			if persistence then
				persistence.Update(player, function(profile)
					profile.Lessons[change.Id] = true
				end)
			end
			local stats = services.Stats
			if stats then
				stats.Add(player, "LessonsCompleted", 1)
				stats.Award(player, "LessonComplete", "lesson:" .. change.Id)
				stats.Activity(player, "Training complete: " .. (if definition then definition.Title else change.Id))
				stats.SendProfile(player)
			end
			notify(player, "LESSON COMPLETE: " .. string.upper(if definition then definition.Title else change.Id), "Success")
		end
	end
end

local function trainingPilot(record: WalkerRecord): Player?
	if record.OpMode == "Training" and record.Pilot then
		return record.Pilot
	end
	return nil
end

function Mission.Lessons(player: Player): { LessonRules.Entry }
	return LessonRules.List(lessonState(player))
end

------------------------------------------------------------------------------
-- Operational mode
------------------------------------------------------------------------------

function Mission.SetOpMode(player: Player, record: WalkerRecord, mode: string): (boolean, string?)
	local t = now()
	local ok, reason = MissionRules.CanSwitchMode({
		Current = record.OpMode,
		Target = mode,
		Authorised = authorised(player, record),
		Power = record.Power,
		Motion = record.Motion,
		Speed = speedOf(record),
		Now = t,
		ChangedAt = record.OpModeChangedAt,
	})
	if not ok then
		return false, reason
	end
	if record.OpMode == mode then
		return true, nil
	end
	-- Leaving maintenance cancels a repair in progress.
	if record.Repairing ~= "" then
		record.Repairing = ""
		publish(record, Attributes.Repairing, "")
	end
	record.OpMode = mode
	record.OpModeChangedAt = t
	publish(record, Attributes.OpMode, mode)
	notify(record.Pilot or player, string.upper(mode) .. " MODE: " .. MissionRules.Describe(mode), "Info")
	return true, nil
end

------------------------------------------------------------------------------
-- Scan
------------------------------------------------------------------------------

local function contactsNear(record: WalkerRecord, range: number): number
	local count = 0
	local origin = record.Root.Position
	for _, model in CollectionService:GetTagged(Config.Targeting.TargetTag) do
		if model:IsA("Model") and model.Parent then
			local pivot = model:GetPivot().Position
			if (pivot - origin).Magnitude <= range then
				count += 1
			end
		end
	end
	local registry = services.WalkerRegistry
	if registry then
		for _, other in registry.All() do
			if other ~= record and other.Power ~= "STORED" and (other.Root.Position - origin).Magnitude <= range then
				count += 1
			end
		end
	end
	return count
end

function Mission.Scan(player: Player, record: WalkerRecord): (boolean, string?)
	local t = now()
	local ok, reason = MissionRules.CanScan({
		IsPilot = record.Pilot == player,
		OpMode = record.OpMode,
		Power = record.Power,
		SensorsOnline = record.Effects.TargetingOnline,
		Now = t,
		ReadyAt = record.ScanReadyAt,
	})
	if not ok then
		return false, reason
	end
	record.ScanUntil = t + Config.Targeting.ScanDuration
	record.ScanReadyAt = t + Config.Targeting.ScanCooldown
	publish(record, Attributes.ScanUntil, record.ScanUntil)
	publish(record, Attributes.ScanReadyAt, record.ScanReadyAt)
	local range = Config.Targeting.Range * 1.5
	local found = contactsNear(record, range)
	notify(player, string.format("SCAN COMPLETE - %d CONTACT%s WITHIN %d STUDS", found, if found == 1 then "" else "S", math.floor(range)), "Info")
	return true, nil
end

------------------------------------------------------------------------------
-- Maintenance
------------------------------------------------------------------------------

local function bayFor(record: WalkerRecord): BasePart?
	local best: BasePart? = nil
	local bestSupply = -1
	for _, bay in CollectionService:GetTagged(Config.Maintenance.BayTag) do
		if bay:IsA("BasePart") and bay:IsDescendantOf(Workspace) then
			if MissionRules.InBay(record.Root.Position, bay.Position, Config.Maintenance.BayRadius) then
				local supply = bay:GetAttribute(Attributes.BaySupply)
				local s = if type(supply) == "number" then supply else 0
				if s > bestSupply then
					best = bay
					bestSupply = s
				end
			end
		end
	end
	return best
end

local function supplyOf(bay: BasePart?): number
	if not bay then
		return 0
	end
	local supply = bay:GetAttribute(Attributes.BaySupply)
	return if type(supply) == "number" then supply else 0
end

local function repairCheck(player: Player?, record: WalkerRecord, component: string): (boolean, string?, BasePart?)
	local bay = bayFor(record)
	local maxHealth = (Config.Components.MaxHealth :: any)[component] or 0
	local ok, reason = MissionRules.CanRepair({
		Authorised = if player then authorised(player, record) else true,
		OpMode = record.OpMode,
		Power = record.Power,
		Component = component,
		Health = record.Health[component] or 0,
		MaxHealth = maxHealth,
		InBay = bay ~= nil,
		Supply = supplyOf(bay),
	})
	return ok, reason, bay
end

function Mission.Repair(player: Player, record: WalkerRecord, component: string): (boolean, string?)
	local ok, reason = repairCheck(player, record, component)
	if not ok then
		return false, reason
	end
	record.Repairing = component
	publish(record, Attributes.Repairing, component)
	local seconds = MissionRules.RepairEstimate(((Config.Components.MaxHealth :: any)[component] or 0) - (record.Health[component] or 0))
	notify(player, string.format("REPAIRING %s - EST. %dS", labelOf(component), math.ceil(seconds)), "Info")
	return true, nil
end

local function finishRepair(record: WalkerRecord, component: string, completed: boolean, reason: string?)
	record.Repairing = ""
	publish(record, Attributes.Repairing, "")
	local vehicle = services.VehicleController
	if vehicle then
		vehicle.RefreshHealth(record)
	end
	local player = record.Pilot or record.Owner
	if completed then
		notify(player, "REPAIR COMPLETE: " .. labelOf(component), "Success")
		if player then
			local stats = services.Stats
			if stats then
				stats.Add(player, "Repairs", 1)
				stats.Activity(player, "Repaired " .. string.lower(component))
			end
		end
	elseif reason then
		notify(player, "REPAIR STOPPED: " .. reason, "Warning")
	end
end

local function stepRepairs(dt: number)
	local registry = services.WalkerRegistry
	if not registry then
		return
	end
	for _, record in registry.All() do
		local component = record.Repairing
		if component ~= "" then
			local ok, reason, bay = repairCheck(nil, record, component)
			local maxHealth = (Config.Components.MaxHealth :: any)[component] or 0
			if not ok or not bay then
				local done = (record.Health[component] or 0) >= maxHealth
				finishRepair(record, component, done, if done then nil else reason)
			else
				local m = Config.Maintenance
				local supply = supplyOf(bay)
				local added, used = MissionRules.RepairStep(record.Health[component] or 0, maxHealth, supply, m.RepairRate, m.SupplyPerHealth, dt)
				if added > 0 then
					ComponentModel.Repair(record.Health, component, added)
					bay:SetAttribute(Attributes.BaySupply, math.max(0, supply - used))
				end
				repairTimers[record] = (repairTimers[record] or 0) + dt
				if repairTimers[record] >= REPAIR_PUBLISH_INTERVAL then
					repairTimers[record] = 0
					local vehicle = services.VehicleController
					if vehicle then
						vehicle.RefreshHealth(record)
					end
				end
				if (record.Health[component] or 0) >= maxHealth then
					finishRepair(record, component, true, nil)
				end
			end
		end
	end
	-- Bay supply regeneration.
	for _, bay in CollectionService:GetTagged(Config.Maintenance.BayTag) do
		if bay:IsA("BasePart") then
			local maxSupply = bay:GetAttribute(Attributes.BayMaxSupply)
			local m = if type(maxSupply) == "number" then maxSupply else Config.Maintenance.BayMaxSupply
			local supply = supplyOf(bay)
			if supply < m then
				bay:SetAttribute(Attributes.BaySupply, MissionRules.Regen(supply, m, Config.Maintenance.BaySupplyRegen, dt))
			end
		end
	end
end

------------------------------------------------------------------------------
-- Lock achievement (training) — validated against the real geometry
------------------------------------------------------------------------------

function Mission.LockAchieved(player: Player, record: WalkerRecord, targetId: string): (boolean, string?)
	local combat = services.Combat
	if not combat then
		return false, "TARGETING UNAVAILABLE"
	end
	local ok, reason = combat.ValidateLock(record, targetId)
	if not ok then
		return false, nil -- silent: the client lock is cosmetic, the server just does not count it
	end
	local _ = reason
	if trainingPilot(record) == player and combat.IsTrainingTarget(targetId) then
		lessonEvent(player, { Kind = "LockAchieved" })
	end
	return true, nil
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

function Mission.Init(registry: { [string]: any })
	services = registry
end

function Mission.Start()
	notifyRemote = Remotes.GetEvent(Remotes.Notify)
	local vehicle = services.VehicleController
	local events = vehicle.Events
	events.EngineStarted:Connect(function(record: WalkerRecord)
		local pilot = trainingPilot(record)
		if pilot then
			lessonEvent(pilot, { Kind = "EngineStarted" })
		end
	end)
	events.Moved:Connect(function(record: WalkerRecord, distance: number)
		local pilot = trainingPilot(record)
		if pilot then
			lessonEvent(pilot, { Kind = "Moved", Distance = distance, MoveMode = record.MoveMode, Crouch = record.Crouch })
		end
	end)
	events.Jumped:Connect(function(record: WalkerRecord)
		local pilot = trainingPilot(record)
		if pilot then
			lessonEvent(pilot, { Kind = "Jumped" })
		end
	end)
	events.ShieldChanged:Connect(function(record: WalkerRecord, active: boolean)
		local pilot = trainingPilot(record)
		if pilot and active then
			lessonEvent(pilot, { Kind = "ShieldActivated" })
		end
	end)
	local combat = services.Combat
	if combat and combat.Events then
		combat.Events.TargetDestroyed:Connect(function(target: Model, shooter: Player?)
			if not shooter or not combat.IsTrainingTarget(target) then
				return
			end
			local registry = services.WalkerRegistry
			local record = if registry then registry.ByPilot(shooter) else nil
			if record and trainingPilot(record) == shooter then
				lessonEvent(shooter, { Kind = "TargetDestroyed" })
			end
		end)
	end
	local persistence = services.Persistence
	if persistence and persistence.ProfileLoaded then
		persistence.ProfileLoaded:Connect(function(player: Player)
			lessonStates[player] = nil -- rebuild from the loaded profile
		end)
	end
	Players.PlayerRemoving:Connect(function(player)
		lessonStates[player] = nil
	end)
	local registry = services.WalkerRegistry
	if registry then
		registry.Removed:Connect(function(record: WalkerRecord)
			repairTimers[record] = nil
		end)
	end
	RunService.Heartbeat:Connect(function(dt)
		local ok, err = pcall(stepRepairs, dt)
		if not ok then
			warn("[Walker] Mission repair step failed: " .. tostring(err))
		end
	end)
end

return Mission
