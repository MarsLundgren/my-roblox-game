--!strict
-- The authority for every deployed walker: power/motion state machines, the
-- engine, weapon-heat and shield simulations, component damage and its
-- consequences, piloting (board / exit / network ownership), pilot commands,
-- the movement guard and attribute publishing. See docs/ARCHITECTURE.md §4.
--
-- Pure decisions live in Services/Vehicle/* (Rules, Motion, Sequence,
-- MovementGuard, ExitPlacement) so they are unit tested; this module gathers
-- the live facts, applies the decisions and publishes the results.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Attributes = require(Shared.Attributes)
local VehicleState = require(Shared.State.VehicleState)
local ComponentModel = require(Shared.Sim.ComponentModel)
local ShieldModel = require(Shared.Sim.ShieldModel)
local HeatModel = require(Shared.Sim.HeatModel)
local EngineModel = require(Shared.Sim.EngineModel)
local Remotes = require(Shared.Net.Remotes)
local Signal = require(Shared.Util.Signal)

local Server = script.Parent.Parent
local Types = require(Server.Types)
local Rules = require(script.Parent.Vehicle.Rules)
local Motion = require(script.Parent.Vehicle.Motion)
local Sequence = require(script.Parent.Vehicle.Sequence)
local MovementGuard = require(script.Parent.Vehicle.MovementGuard)
local ExitPlacement = require(script.Parent.Vehicle.ExitPlacement)
local AttributeWriter = require(script.Parent.Vehicle.AttributeWriter)

type WalkerRecord = Types.WalkerRecord
type PowerState = VehicleState.PowerState
type MotionState = VehicleState.MotionState

local VehicleController = {}

VehicleController.Events = {
	PowerChanged = Signal.new(), -- (record, from, to)
	MotionChanged = Signal.new(), -- (record, from, to)
	Boarded = Signal.new(), -- (record, player)
	Unboarded = Signal.new(), -- (record, player)
	EngineStarted = Signal.new(), -- (record)
	Jumped = Signal.new(), -- (record)
	Landed = Signal.new(), -- (record, impactSpeed)
	ModeChanged = Signal.new(), -- (record, mode)
	CrouchChanged = Signal.new(), -- (record, on)
	ShieldChanged = Signal.new(), -- (record, active)
	ComponentDamaged = Signal.new(), -- (record, component, amount, source)
	ComponentFailed = Signal.new(), -- (record, component)
	Destroyed = Signal.new(), -- (record, cause, source)
	Moved = Signal.new(), -- (record, distance) per second while piloted
}

-- Per-walker runtime state that is not part of the shared record type.
type Runtime = {
	Writer: AttributeWriter.AttributeWriter,
	Guard: MovementGuard.State,
	CorrectingUntil: number,
	Air: Motion.Air?,
	PrepAt: number,
	LandedAt: number,
	UngroundedFor: number,
	ExtraHeat: number,
	Flags: { [string]: boolean },
	Failed: { [string]: boolean },
	HealthKey: string,
	MovedDistance: number,
	MovedTimer: number,
	LastPosition: Vector3?,
	Prompt: ProximityPrompt?,
	SpeedLimit: number,
	TurnLimit: number,
	LastAimAt: number,
	Owned: Player?, -- network owner we assigned
	EmergencyPending: boolean,
}

local services: { [string]: any } = {}
local runtime: { [WalkerRecord]: Runtime } = {}
local notifyRemote: RemoteEvent? = nil
local fxRemote: RemoteEvent? = nil
local attributeTimer = 0

local CONTINUOUS_EPSILON = {
	EngineTemp = 0.25,
	EnginePower = 0.01,
	EngineLoad = 0.01,
	Heat = 0.005,
	ShieldEnergy = 0.25,
	AimYaw = math.rad(0.4),
	AimPitch = math.rad(0.4),
}

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function rt(record: WalkerRecord): Runtime?
	return runtime[record]
end

local function label(component: string): string
	return (Config.Components.Labels :: any)[component] or string.upper(component)
end

------------------------------------------------------------------------------
-- Notifications
------------------------------------------------------------------------------

function VehicleController.Notify(player: Player?, text: string, level: string)
	local remote = notifyRemote
	if player and remote and player.Parent == Players then
		remote:FireClient(player, "Notice", { Text = text, Level = level })
	end
end

local function notifyCrew(record: WalkerRecord, text: string, level: string)
	VehicleController.Notify(record.Pilot, text, level)
	if record.Owner and record.Owner ~= record.Pilot then
		VehicleController.Notify(record.Owner, text, level)
	end
end

local function fx(kind: string, data: { [string]: any })
	local remote = fxRemote
	if remote then
		remote:FireAllClients(kind, data)
	end
end

------------------------------------------------------------------------------
-- Physics ownership
------------------------------------------------------------------------------

local function physicsHeld(record: WalkerRecord, r: Runtime): boolean
	-- The root is simulated (unanchored) while the engine runs, and as a wreck.
	-- During a movement-guard correction it is frozen (anchored) at the last
	-- valid position: the server has no pilot input to drive it with.
	if record.Power == "OPERATIONAL" then
		return now() >= r.CorrectingUntil
	end
	return record.Power == "DESTROYED"
end

local function applyOwnership(record: WalkerRecord)
	local r = rt(record)
	local root = record.Root
	if not r or not root.Parent then
		return
	end
	local simulate = physicsHeld(record, r)
	if root.Anchored == simulate then
		root.Anchored = not simulate
	end
	if not simulate then
		r.Owned = nil
		return
	end
	local desired: Player? = nil
	if record.Power == "OPERATIONAL" and record.Pilot and now() >= r.CorrectingUntil then
		desired = record.Pilot
	end
	if r.Owned ~= desired or desired == nil then
		local ok = pcall(function()
			root:SetNetworkOwner(desired)
		end)
		if ok then
			r.Owned = desired
		end
	end
	if desired == nil then
		-- Server-held: hold position with the drive (no pilot input).
		local drive = root:FindFirstChild("Drive")
		if drive and drive:IsA("LinearVelocity") then
			if record.Power == "DESTROYED" then
				drive.MaxAxesForce = Vector3.zero
				drive.VectorVelocity = Vector3.zero
			end
		end
	end
end

------------------------------------------------------------------------------
-- State transitions
------------------------------------------------------------------------------

local function writeState(record: WalkerRecord)
	local r = rt(record)
	if not r then
		return
	end
	local overheating = EngineModel.IsOverheating(record.Engine)
	local display = VehicleState.Display(record.Power, record.Motion, {
		Overheating = overheating,
		Damaged = Rules.IsDamaged(record.Health),
		Emergency = record.Effects.Emergency,
	})
	r.Writer:Set(Attributes.State, display)
end

function VehicleController.SetMotion(record: WalkerRecord, to: MotionState): boolean
	local from = record.Motion
	if from == to or not VehicleState.CanTransitionMotion(from, to) then
		return false
	end
	record.Motion = to
	record.MotionChangedAt = now()
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.MotionState, to)
		r.Writer:Set(Attributes.MotionChangedAt, record.MotionChangedAt)
	end
	writeState(record)
	VehicleController.Events.MotionChanged:Fire(record, from, to)
	return true
end

local function resetMotion(record: WalkerRecord)
	-- Leaving OPERATIONAL: motion collapses to IDLE (crouch is kept as a pose flag only).
	if record.Motion ~= "IDLE" then
		local from = record.Motion
		record.Motion = "IDLE"
		record.MotionChangedAt = now()
		local r = rt(record)
		if r then
			r.Writer:Set(Attributes.MotionState, "IDLE")
			r.Writer:Set(Attributes.MotionChangedAt, record.MotionChangedAt)
			r.Air = nil
		end
		VehicleController.Events.MotionChanged:Fire(record, from, "IDLE")
	end
end

function VehicleController.SetPower(record: WalkerRecord, to: PowerState): boolean
	local from = record.Power
	if not VehicleState.CanTransitionPower(from, to) then
		return false
	end
	local t = now()
	record.Power = to
	record.PowerChangedAt = t
	record.SequenceStage = Sequence.InitialKey(to)
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.PowerState, to)
		r.Writer:Set(Attributes.StateChangedAt, t)
		r.Writer:Set(Attributes.SequenceStage, record.SequenceStage)
	end
	if to ~= "OPERATIONAL" then
		resetMotion(record)
		if record.Crouch and to ~= "SHUTTING_DOWN" then
			record.Crouch = false
			if r then
				r.Writer:Set(Attributes.Crouch, false)
			end
		end
		if record.Shield.Active then
			ShieldModel.SetActive(record.Shield, Rules.ShieldModifiers(record.Effects, record.OpMode, to), false, t)
			if r then
				r.Writer:Set(Attributes.ShieldActive, false)
			end
			VehicleController.Events.ShieldChanged:Fire(record, false)
		end
	end
	if to == "OPERATIONAL" and r then
		MovementGuard.Reset(r.Guard, t, record.Root.CFrame)
		r.CorrectingUntil = 0
		VehicleController.Events.EngineStarted:Fire(record)
	end
	for _, light in record.Rig.Headlights do
		light.Enabled = VehicleState.HasElectricalPower(to) and to ~= "SHUTTING_DOWN"
	end
	if r and r.Prompt then
		r.Prompt.Enabled = to == "STANDBY" and record.Pilot == nil
	end
	applyOwnership(record)
	writeState(record)
	VehicleController.Events.PowerChanged:Fire(record, from, to)
	return true
end

------------------------------------------------------------------------------
-- Health
------------------------------------------------------------------------------

local function healthKey(health: ComponentModel.Health): string
	local parts = {}
	for _, c in Config.Components.Order do
		table.insert(parts, string.format("%.2f", health[c] or 0))
	end
	return table.concat(parts, "|")
end

local function writeHealth(record: WalkerRecord)
	local r = rt(record)
	if not r then
		return
	end
	for _, c in Config.Components.Order do
		r.Writer:Set(Attributes.Health(c), math.floor((record.Health[c] or 0) * 10 + 0.5) / 10)
		r.Writer:Set(Attributes.HealthMax(c), (Config.Components.MaxHealth :: any)[c])
	end
	r.Writer:Set(Attributes.Integrity, math.floor(record.Effects.Integrity * 1000 + 0.5) / 1000)
	r.Writer:Set(Attributes.Emergency, record.Effects.Emergency)
	r.Writer:Set(Attributes.Interference, record.Effects.Interference)
	r.Writer:Set(Attributes.JumpPower, record.Effects.JumpPower)
end

local function writeFlags(record: WalkerRecord, notify: boolean)
	local r = rt(record)
	if not r then
		return
	end
	local flags = ComponentModel.EmergencyFlags(record.Health, EngineModel.IsOverheating(record.Engine))
	if notify then
		for _, notice in Rules.NewFlagNotices(r.Flags, flags) do
			notifyCrew(record, notice.Text, notice.Level)
		end
	end
	table.clear(r.Flags)
	for _, code in flags do
		r.Flags[code] = true
	end
	r.Writer:Set(Attributes.EmergencyFlags, table.concat(flags, ","))
end

-- Recomputes effects, flags and attributes after any health change and applies
-- the functional consequences (failures, emergency shutdown, destruction).
function VehicleController.RefreshHealth(record: WalkerRecord, source: { [string]: any }?)
	local r = rt(record)
	if not r then
		return
	end
	local key = healthKey(record.Health)
	record.Effects = ComponentModel.Effects(record.Health)
	r.HealthKey = key
	writeHealth(record)

	-- Newly failed components.
	local failedNow: { [string]: boolean } = {}
	for _, c in Rules.FailedComponents(record.Health) do
		failedNow[c] = true
		if not r.Failed[c] then
			VehicleController.Events.ComponentFailed:Fire(record, c)
			notifyCrew(record, Rules.FailureText(c), "Critical")
			fx("ComponentFailure", { WalkerId = record.Id, Component = c })
		end
	end
	r.Failed = failedNow

	writeFlags(record, true)

	if record.Effects.Destroyed and record.Power ~= "DESTROYED" then
		VehicleController.Destroy(record, "Damage", source)
		return
	end
	-- Engine failure while running: emergency shutdown (once on the ground).
	if record.Effects.EngineFailed and (record.Power == "OPERATIONAL" or record.Power == "STARTING") then
		r.EmergencyPending = true
	end
	writeState(record)
end

-- Applies damage to a component through the shield. Returns the damage the
-- components actually took.
function VehicleController.ApplyDamage(
	record: WalkerRecord,
	component: string,
	amount: number,
	source: { Player: Player?, Kind: string, Position: Vector3? }
): number
	if record.Power == "DESTROYED" or record.Power == "STORED" then
		return 0
	end
	if type(amount) ~= "number" or amount ~= amount or amount <= 0 then
		return 0
	end
	if (Config.Components.MaxHealth :: any)[component] == nil then
		component = "Body"
	end
	local t = now()
	local mods = Rules.ShieldModifiers(record.Effects, record.OpMode, record.Power)
	local passed, absorbed, depleted = ShieldModel.Absorb(record.Shield, mods, amount, t)
	local r = rt(record)
	if absorbed > 0 then
		fx("ShieldHit", { WalkerId = record.Id, Position = source.Position, Amount = absorbed })
		if r then
			r.Writer:Set(Attributes.ShieldEnergy, record.Shield.Energy)
		end
	end
	if depleted then
		if r then
			r.Writer:Set(Attributes.ShieldActive, false)
			r.Writer:Set(Attributes.ShieldCooldownUntil, record.Shield.CooldownUntil)
		end
		notifyCrew(record, "SHIELD DEPLETED", "Warning")
		VehicleController.Events.ShieldChanged:Fire(record, false)
	end
	if passed <= 0 then
		return 0
	end
	local applied = ComponentModel.ApplyDamage(record.Health, component, passed)
	local total = 0
	for c, value in applied do
		if value > 0 then
			total += value
			VehicleController.Events.ComponentDamaged:Fire(record, c, value, source)
		end
	end
	if total > 0 then
		VehicleController.RefreshHealth(record, source :: any)
	end
	return total
end

------------------------------------------------------------------------------
-- Piloting
------------------------------------------------------------------------------

local function humanoidOf(player: Player): Humanoid?
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	if humanoid and humanoid.Health > 0 then
		return humanoid
	end
	return nil
end

function VehicleController.CanControl(player: Player, record: WalkerRecord): boolean
	return record.Pilot == player and record.Power ~= "DESTROYED"
end

local function isAdmin(player: Player): boolean
	local admin = services.Admin
	return admin ~= nil and admin.IsAdmin(player) == true
end

function VehicleController.Board(player: Player, record: WalkerRecord): (boolean, string?)
	if record.Pilot then
		return false, "COCKPIT OCCUPIED"
	end
	if player.UserId ~= record.OwnerUserId and not isAdmin(player) then
		return false, "NOT YOUR WALKER"
	end
	if not VehicleState.CanPilotEnter(record.Power) then
		return false, "BOARDING ONLY IN STANDBY"
	end
	local registry = services.WalkerRegistry
	if registry and registry.ByPilot(player) then
		return false, "ALREADY PILOTING A WALKER"
	end
	local humanoid = humanoidOf(player)
	if not humanoid then
		return false, "PILOT UNAVAILABLE"
	end
	local character = player.Character :: Model
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") and (hrp.Position - record.Seat.Position).Magnitude > 30 then
		return false, "TOO FAR FROM THE COCKPIT"
	end
	record.Seat.Disabled = false
	record.Seat:Sit(humanoid)
	record.Pilot = player
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.PilotUserId, player.UserId)
		r.Writer:Set(Attributes.PilotName, player.Name)
		r.Writer:Set(Attributes.PilotDisplayName, player.DisplayName)
		if r.Prompt then
			r.Prompt.Enabled = false
		end
	end
	player:SetAttribute(Attributes.PlayerPiloting, record.Id)
	VehicleController.Events.Boarded:Fire(record, player)
	VehicleController.Notify(player, "PILOT ABOARD - PRESS E TO START ENGINE", "Info")
	return true, nil
end

local function placeCharacter(record: WalkerRecord, player: Player)
	local character = player.Character
	if not character then
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { record.Model, character }
	local origin = record.Root.CFrame
	for _, candidate in ExitPlacement.Candidates(origin) do
		local from = candidate + Vector3.new(0, 8, 0)
		local hit = Workspace:Raycast(from, Vector3.new(0, -40, 0), params)
		if hit then
			character:PivotTo(CFrame.new(hit.Position + Vector3.new(0, 3.2, 0)) * origin.Rotation)
			return
		end
	end
	character:PivotTo(CFrame.new(origin.Position + origin.RightVector * Config.Deployment.ExitClearance))
end

function VehicleController.Unboard(record: WalkerRecord, reason: string?)
	local player = record.Pilot
	if not player then
		return
	end
	record.Pilot = nil
	local weld = record.Seat:FindFirstChild("SeatWeld")
	if weld then
		weld:Destroy()
	end
	local humanoid = humanoidOf(player)
	if humanoid then
		humanoid.Sit = false
		humanoid.Jump = true
	end
	if player.Parent == Players then
		player:SetAttribute(Attributes.PlayerPiloting, "")
		placeCharacter(record, player)
	end
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.PilotUserId, 0)
		r.Writer:Set(Attributes.PilotName, "")
		r.Writer:Set(Attributes.PilotDisplayName, "")
		if r.Prompt then
			r.Prompt.Enabled = record.Power == "STANDBY"
		end
	end
	-- Leaving a running walker (disconnect, death): it shuts itself down.
	if record.Power == "OPERATIONAL" and not VehicleState.IsAirborne(record.Motion) then
		VehicleController.SetPower(record, "SHUTTING_DOWN")
	elseif record.Power == "STARTING" then
		VehicleController.SetPower(record, "STANDBY")
	end
	applyOwnership(record)
	VehicleController.Events.Unboarded:Fire(record, player)
	if reason and player.Parent == Players then
		VehicleController.Notify(player, reason, "Info")
	end
end

function VehicleController.Destroy(record: WalkerRecord, cause: string, source: { [string]: any }?)
	if record.Power == "DESTROYED" then
		return
	end
	local position = record.Root.Position
	record.DestroyedAt = now()
	VehicleController.SetPower(record, "DESTROYED")
	for _, c in Config.Components.Order do
		if c ~= "Body" then
			record.Health[c] = math.min(record.Health[c] or 0, 0)
		end
	end
	record.Effects = ComponentModel.Effects(record.Health)
	writeHealth(record)
	writeFlags(record, false)
	local pilot = record.Pilot
	if pilot then
		VehicleController.Notify(pilot, "CRITICAL VEHICLE DAMAGE - WALKER DESTROYED", "Critical")
		VehicleController.Unboard(record, nil)
	end
	if record.Owner and record.Owner ~= pilot then
		VehicleController.Notify(record.Owner, "YOUR WALKER WAS DESTROYED", "Critical")
	end
	fx("Destroyed", { WalkerId = record.Id, Position = position })
	VehicleController.Events.Destroyed:Fire(record, cause, source)
end

------------------------------------------------------------------------------
-- Commands
------------------------------------------------------------------------------

local function shieldMods(record: WalkerRecord): ShieldModel.Modifiers
	return Rules.ShieldModifiers(record.Effects, record.OpMode, record.Power)
end

local function setShield(record: WalkerRecord, on: boolean): (boolean, string?)
	if on and record.Power ~= "OPERATIONAL" then
		return false, "ENGINE OFFLINE"
	end
	local ok, reason = ShieldModel.SetActive(record.Shield, shieldMods(record), on, now())
	if not ok then
		return false, reason
	end
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.ShieldActive, record.Shield.Active)
		r.Writer:Set(Attributes.ShieldCooldownUntil, record.Shield.CooldownUntil)
	end
	writeState(record)
	VehicleController.Events.ShieldChanged:Fire(record, record.Shield.Active)
	return true, nil
end

local function setCrouch(record: WalkerRecord, on: boolean): (boolean, string?)
	local ok, reason = Rules.CrouchCheck(on, record.Power, record.Motion)
	if not ok then
		return false, reason
	end
	if record.Crouch == on then
		return true, nil
	end
	record.Crouch = on
	local r = rt(record)
	if r then
		r.Writer:Set(Attributes.Crouch, on)
	end
	if Motion.IsGroundState(record.Motion) then
		VehicleController.SetMotion(record, Motion.Base(record.Motion, 0, on))
	end
	VehicleController.Events.CrouchChanged:Fire(record, on)
	return true, nil
end

local function startJump(record: WalkerRecord): (boolean, string?)
	local r = rt(record)
	if not r then
		return false, "JUMP UNAVAILABLE"
	end
	local t = now()
	local ok, reason = Rules.JumpCheck({
		Power = record.Power,
		Motion = record.Motion,
		Now = t,
		JumpReadyAt = record.JumpReadyAt,
		Emergency = record.Effects.Emergency,
		JumpAvailable = record.Effects.JumpAvailable,
		OpMode = record.OpMode,
		Correcting = t < r.CorrectingUntil,
	})
	if not ok then
		return false, reason
	end
	if not VehicleController.SetMotion(record, "JUMP_PREP") then
		return false, "JUMP UNAVAILABLE"
	end
	r.PrepAt = t
	record.JumpReadyAt = t + Config.Jump.Cooldown
	r.Writer:Set(Attributes.JumpReadyAt, record.JumpReadyAt)
	return true, nil
end

local function engineCommand(player: Player, record: WalkerRecord, on: boolean): (boolean, string?)
	if on then
		local ok, reason = Rules.EngineStartCheck({
			Power = record.Power,
			HasPilot = record.Pilot == player,
			EngineCondition = ComponentModel.Fraction(record.Health, "Engine"),
			Now = now(),
			RestartAt = record.EngineRestartAt,
		})
		if not ok then
			return false, reason
		end
		VehicleController.SetPower(record, "STARTING")
		return true, nil
	end
	local ok, reason, action = Rules.EngineStopCheck(record.Power, record.Motion)
	if not ok then
		return false, reason
	end
	if action == "Abort" then
		VehicleController.SetPower(record, "STANDBY")
		VehicleController.Notify(player, "STARTUP ABORTED", "Info")
	else
		VehicleController.SetPower(record, "SHUTTING_DOWN")
	end
	return true, nil
end

local function missionCall(name: string, ...: any): (boolean, string?)
	local mission = services.Mission
	if not mission or type(mission[name]) ~= "function" then
		return false, "MISSION SYSTEMS UNAVAILABLE"
	end
	return mission[name](...)
end

function VehicleController.HandleCommand(player: Player, record: WalkerRecord, command: string, args: { [string]: any }): (boolean, string?)
	if record.Pilot ~= player then
		return false, "YOU ARE NOT THE PILOT OF THIS WALKER"
	end
	if command == "Exit" then
		local ok, reason = Rules.ExitCheck(record.Power)
		if not ok then
			return false, reason
		end
		VehicleController.Unboard(record, nil)
		return true, nil
	end
	if record.Power == "DESTROYED" then
		return false, "VEHICLE DESTROYED"
	end
	if command == "Engine" then
		return engineCommand(player, record, args.On == true)
	elseif command == "MoveMode" then
		local mode = args.Mode
		if not Rules.IsMoveMode(mode) then
			return false, "UNKNOWN MODE"
		end
		if record.MoveMode ~= mode then
			record.MoveMode = mode
			local r = rt(record)
			if r then
				r.Writer:Set(Attributes.MoveMode, mode)
			end
			VehicleController.Events.ModeChanged:Fire(record, mode)
		end
		return true, nil
	elseif command == "Crouch" then
		return setCrouch(record, args.On == true)
	elseif command == "Jump" then
		return startJump(record)
	elseif command == "Shield" then
		return setShield(record, args.On == true)
	elseif command == "Fire" then
		local combat = services.Combat
		if not combat then
			return false, "WEAPON SYSTEM UNAVAILABLE"
		end
		return combat.Fire(player, record, args)
	elseif command == "Scan" then
		return missionCall("Scan", player, record)
	elseif command == "OpMode" then
		return missionCall("SetOpMode", player, record, args.Mode)
	elseif command == "Repair" then
		return missionCall("Repair", player, record, args.Component)
	elseif command == "LockAchieved" then
		return missionCall("LockAchieved", player, record, args.TargetId)
	end
	return false, "UNKNOWN COMMAND"
end

function VehicleController.SetAim(player: Player, record: WalkerRecord, yaw: number, pitch: number)
	if record.Pilot ~= player or record.Power == "DESTROYED" then
		return
	end
	local y, p = Rules.ClampAim(yaw, pitch)
	record.AimYaw = y
	record.AimPitch = p
	local r = rt(record)
	if r then
		r.LastAimAt = now()
		r.Writer:SetContinuous(Attributes.AimYaw, y, CONTINUOUS_EPSILON.AimYaw)
		r.Writer:SetContinuous(Attributes.AimPitch, p, CONTINUOUS_EPSILON.AimPitch)
	end
end

------------------------------------------------------------------------------
-- Registration
------------------------------------------------------------------------------

local function createPrompt(record: WalkerRecord): ProximityPrompt
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "BoardPrompt"
	prompt.ActionText = "BOARD"
	prompt.ObjectText = record.Designation
	prompt.KeyboardKeyCode = Enum.KeyCode.F
	prompt.HoldDuration = 0.4
	prompt.MaxActivationDistance = 14
	prompt.RequiresLineOfSight = false
	prompt.Enabled = record.Power == "STANDBY"
	prompt.Parent = record.Seat
	prompt.Triggered:Connect(function(player)
		local ok, reason = VehicleController.Board(player, record)
		if not ok and reason then
			VehicleController.Notify(player, reason, "Warning")
		end
	end)
	return prompt
end

local function writeAll(record: WalkerRecord)
	local r = rt(record)
	if not r then
		return
	end
	local w = r.Writer
	w:Set(Attributes.WalkerId, record.Id)
	w:Set(Attributes.Serial, record.Serial)
	w:Set(Attributes.Designation, record.Designation)
	w:Set(Attributes.Classification, record.Classification)
	w:Set(Attributes.OwnerUserId, record.OwnerUserId)
	w:Set(Attributes.PilotUserId, if record.Pilot then record.Pilot.UserId else 0)
	w:Set(Attributes.PilotName, if record.Pilot then record.Pilot.Name else "")
	w:Set(Attributes.PilotDisplayName, if record.Pilot then record.Pilot.DisplayName else "")
	w:Set(Attributes.PowerState, record.Power)
	w:Set(Attributes.MotionState, record.Motion)
	w:Set(Attributes.StateChangedAt, record.PowerChangedAt)
	w:Set(Attributes.MotionChangedAt, record.MotionChangedAt)
	w:Set(Attributes.SequenceStage, record.SequenceStage)
	w:Set(Attributes.MoveMode, record.MoveMode)
	w:Set(Attributes.Crouch, record.Crouch)
	w:Set(Attributes.OpMode, record.OpMode)
	w:Set(Attributes.SpeedLimit, 0)
	w:Set(Attributes.TurnLimit, 0)
	w:Set(Attributes.JumpReadyAt, record.JumpReadyAt)
	w:Set(Attributes.EngineRestartAt, record.EngineRestartAt)
	w:Set(Attributes.EngineTemp, record.Engine.Temp)
	w:Set(Attributes.EnginePower, record.Engine.Power)
	w:Set(Attributes.EngineLoad, record.Engine.Load)
	w:Set(Attributes.Heat, record.Heat.Heat)
	w:Set(Attributes.Overheated, record.Heat.Overheated)
	w:Set(Attributes.WeaponJammedUntil, record.WeaponJammedUntil)
	w:Set(Attributes.ShotsFired, record.ShotsFired)
	w:Set(Attributes.AimYaw, record.AimYaw)
	w:Set(Attributes.AimPitch, record.AimPitch)
	w:Set(Attributes.ShieldEnergy, record.Shield.Energy)
	w:Set(Attributes.ShieldMax, ShieldModel.MaxEnergy(shieldMods(record)))
	w:Set(Attributes.ShieldActive, record.Shield.Active)
	w:Set(Attributes.ShieldCooldownUntil, record.Shield.CooldownUntil)
	w:Set(Attributes.ShieldFailed, record.Shield.Failed)
	w:Set(Attributes.ScanUntil, record.ScanUntil)
	w:Set(Attributes.ScanReadyAt, record.ScanReadyAt)
	w:Set(Attributes.Repairing, record.Repairing)
	w:Set(Attributes.Grounded, true)
	writeHealth(record)
	writeFlags(record, false)
	writeState(record)
end

local function register(record: WalkerRecord)
	if runtime[record] then
		return
	end
	local r: Runtime = {
		Writer = AttributeWriter.new(record.Model),
		Guard = MovementGuard.new(),
		CorrectingUntil = 0,
		Air = nil,
		PrepAt = 0,
		LandedAt = 0,
		UngroundedFor = 0,
		ExtraHeat = 0,
		Flags = {},
		Failed = {},
		HealthKey = healthKey(record.Health),
		MovedDistance = 0,
		MovedTimer = 0,
		LastPosition = nil,
		Prompt = nil,
		SpeedLimit = 0,
		TurnLimit = 0,
		LastAimAt = 0,
		Owned = nil,
		EmergencyPending = false,
	}
	runtime[record] = r
	record.Effects = ComponentModel.Effects(record.Health)
	for _, c in Rules.FailedComponents(record.Health) do
		r.Failed[c] = true
	end
	r.Prompt = createPrompt(record)
	writeAll(record)
	-- Pilot death while seated: eject (the walker shuts itself down).
	record.Maid:Add(record.Seat:GetPropertyChangedSignal("Occupant"):Connect(function()
		local occupant = record.Seat.Occupant
		local pilot = record.Pilot
		if pilot and (occupant == nil or Players:GetPlayerFromCharacter(occupant.Parent :: Model) ~= pilot) then
			task.defer(function()
				if record.Pilot == pilot and (record.Seat.Occupant == nil) then
					-- The seat weld broke (character reset / jumped out): only allowed when exit is allowed.
					if VehicleState.CanPilotExit(record.Power) or humanoidOf(pilot) == nil then
						VehicleController.Unboard(record, nil)
					else
						local humanoid = humanoidOf(pilot)
						if humanoid then
							record.Seat:Sit(humanoid) -- pilot lock: re-seat
							VehicleController.Notify(pilot, "PILOT LOCK ENGAGED - SHUT DOWN THE ENGINE TO EXIT", "Warning")
						end
					end
				end
			end)
		end
	end))
end

local function unregister(record: WalkerRecord)
	local r = runtime[record]
	if not r then
		return
	end
	if record.Pilot then
		local pilot = record.Pilot
		record.Pilot = nil
		if pilot.Parent == Players then
			pilot:SetAttribute(Attributes.PlayerPiloting, "")
		end
		VehicleController.Events.Unboarded:Fire(record, pilot)
	end
	runtime[record] = nil
end

------------------------------------------------------------------------------
-- Simulation loop
------------------------------------------------------------------------------

local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.IgnoreWater = false

local function groundDistance(record: WalkerRecord): number?
	local exclude: { Instance } = { record.Model }
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(exclude, player.Character)
		end
	end
	groundParams.FilterDescendantsInstances = exclude
	local origin = record.Root.Position
	local hit = Workspace:Raycast(origin, Vector3.new(0, -Config.Movement.GroundProbeLength, 0), groundParams)
	if not hit then
		return nil
	end
	return origin.Y - hit.Position.Y
end

local function stepSequence(record: WalkerRecord, t: number)
	local stages = Sequence.StagesFor(record.Power)
	if not stages then
		return
	end
	local r = rt(record)
	if not r then
		return
	end
	local progress = Sequence.Progress(stages, t - record.PowerChangedAt, record.SequenceStage)
	if progress.Changed then
		record.SequenceStage = progress.Key
		r.Writer:Set(Attributes.SequenceStage, progress.Key)
	end
	if progress.Finished then
		local completion = Sequence.Completion(record.Power)
		if completion then
			VehicleController.SetPower(record, completion)
			if completion == "OPERATIONAL" then
				VehicleController.Notify(record.Pilot, "ALL SYSTEMS OPERATIONAL", "Success")
			elseif completion == "STANDBY" then
				VehicleController.Notify(record.Pilot, "ENGINE OFFLINE - PILOT LOCK RELEASED", "Info")
			end
		end
	end
end

local function stepMotion(record: WalkerRecord, r: Runtime, t: number, dt: number, horizontalSpeed: number)
	if record.Power ~= "OPERATIONAL" then
		return
	end
	local root = record.Root
	local distance = groundDistance(record)
	local verticalVelocity = root.AssemblyLinearVelocity.Y
	local grounded = Motion.IsGrounded(distance)
	r.Writer:Set(Attributes.Grounded, grounded)
	local motion = record.Motion

	if motion == "JUMP_PREP" then
		if Motion.PrepFinished(r.PrepAt, t) then
			if VehicleController.SetMotion(record, "AIRBORNE") then
				r.Air = Motion.NewAir(t, true)
				r.ExtraHeat += Config.Jump.EngineHeat
				MovementGuard.AllowBoost(r.Guard, t + Config.Jump.MaxAirTime)
				VehicleController.Events.Jumped:Fire(record)
			end
		end
		return
	end

	if motion == "AIRBORNE" then
		local air = r.Air
		if not air then
			air = Motion.NewAir(t, false)
			r.Air = air
		end
		local a = air :: Motion.Air
		Motion.ObserveAir(a, distance, verticalVelocity)
		local decision = Motion.LandingDecision(a, t, distance, verticalVelocity)
		if decision ~= "Airborne" then
			local impact = Motion.ImpactSpeed(a)
			r.Air = nil
			if VehicleController.SetMotion(record, "LANDING") then
				r.LandedAt = t
				VehicleController.Events.Landed:Fire(record, impact)
				local damage = Rules.HardLandingDamage(impact)
				if damage > 0 then
					local half = damage / 2
					VehicleController.ApplyDamage(record, "LeftLeg", half, { Player = nil, Kind = "Landing", Position = root.Position })
					VehicleController.ApplyDamage(record, "RightLeg", half, { Player = nil, Kind = "Landing", Position = root.Position })
					VehicleController.Notify(record.Pilot, "HARD LANDING - LEG DAMAGE", "Warning")
				end
			end
		end
		return
	end

	if motion == "LANDING" then
		if Motion.LandingFinished(r.LandedAt, t) then
			VehicleController.SetMotion(record, Motion.Base("IDLE", horizontalSpeed, record.Crouch))
			if record.Motion == "LANDING" then
				VehicleController.SetMotion(record, "IDLE")
			end
		end
		return
	end

	-- Ground states: detect unplanned drops (walking off a ledge).
	if grounded then
		r.UngroundedFor = 0
	else
		r.UngroundedFor += dt
	end
	if Motion.ShouldBecomeAirborne(distance, r.UngroundedFor) then
		if VehicleController.SetMotion(record, "AIRBORNE") then
			r.Air = Motion.NewAir(t, false)
		end
		return
	end
	local base = Motion.Base(motion, horizontalSpeed, record.Crouch)
	if base ~= motion then
		VehicleController.SetMotion(record, base)
	end
end

local function stepGuard(record: WalkerRecord, r: Runtime, t: number, dt: number)
	MovementGuard.NoteLimit(r.Guard, t, r.SpeedLimit)
	MovementGuard.Decay(r.Guard, dt)
	if record.Power ~= "OPERATIONAL" or not record.Pilot then
		return
	end
	if t < r.CorrectingUntil then
		return
	end
	if r.Owned and r.CorrectingUntil > 0 then
		-- correction just ended (ownership was handed back by applyOwnership)
		r.CorrectingUntil = 0
	end
	if not MovementGuard.Due(r.Guard, t) then
		return
	end
	local result = MovementGuard.Sample(r.Guard, t, record.Root.CFrame)
	if result.Tripped then
		local valid = r.Guard.LastValid or record.Root.CFrame
		r.CorrectingUntil = t + MovementGuard.CorrectionTime
		pcall(function()
			record.Root:SetNetworkOwner(nil)
		end)
		r.Owned = nil
		record.Root.AssemblyLinearVelocity = Vector3.zero
		record.Model:PivotTo(valid * record.Root.CFrame:ToObjectSpace(record.Model:GetPivot()))
		MovementGuard.Reset(r.Guard, t, valid)
		VehicleController.Notify(record.Pilot, "MOVEMENT CORRECTED", "Warning")
		warn(string.format("[Walker] Movement guard corrected walker %s (pilot %s, %.1f studs/s, allowed %.1f)", record.Id, record.Pilot.Name, result.Speed or 0, result.Allowed))
	end
end

local function stepRecord(record: WalkerRecord, r: Runtime, t: number, dt: number)
	if not record.Model.Parent or not record.Root.Parent then
		return
	end
	stepSequence(record, t)

	local velocity = if record.Root.Anchored then Vector3.zero else record.Root.AssemblyLinearVelocity
	local horizontal = Vector3.new(velocity.X, 0, velocity.Z)
	local speed = horizontal.Magnitude

	-- Movement observation and motion state.
	stepMotion(record, r, t, dt, speed)

	-- Engine.
	local elapsed = t - record.PowerChangedAt
	local firing = t - record.LastFireAt < Rules.FiringWindow
	EngineModel.Step(record.Engine, {
		Running = Rules.EngineRunning(record.Power, elapsed) and record.Power ~= "DESTROYED",
		Demand = Rules.EngineDemand(record.MoveMode, speed, firing),
		Performance = record.Effects.EnginePerformance,
		HeatMultiplier = record.Effects.EngineHeatMultiplier,
		ExtraHeat = r.ExtraHeat,
	}, dt)
	r.ExtraHeat = 0

	-- Emergency shutdown: critical temperature or engine failure (never mid-air).
	if record.Power == "OPERATIONAL" and (EngineModel.IsCritical(record.Engine) or r.EmergencyPending) then
		if not VehicleState.IsAirborne(record.Motion) and record.Motion ~= "LANDING" then
			r.EmergencyPending = false
			local reason = if record.Effects.EngineFailed then "ENGINE FAILURE - EMERGENCY SHUTDOWN" else "ENGINE CRITICAL TEMPERATURE - EMERGENCY SHUTDOWN"
			VehicleController.SetPower(record, "SHUTTING_DOWN")
			record.EngineRestartAt = t + Config.Engine.EmergencyRestartLockout
			r.Writer:Set(Attributes.EngineRestartAt, record.EngineRestartAt)
			notifyCrew(record, reason, "Critical")
			fx("Malfunction", { WalkerId = record.Id, Kind = "EmergencyShutdown" })
		end
	elseif record.Power == "STARTING" and r.EmergencyPending then
		r.EmergencyPending = false
		VehicleController.SetPower(record, "STANDBY")
		notifyCrew(record, "ENGINE FAILURE - START ABORTED", "Critical")
	end

	-- Weapon heat.
	local wasOverheated = record.Heat.Overheated
	HeatModel.Step(record.Heat, dt)
	if wasOverheated and not record.Heat.Overheated then
		VehicleController.Notify(record.Pilot, "WEAPON COOLED - READY", "Info")
	end

	-- Shield.
	local mods = shieldMods(record)
	local wasActive = record.Shield.Active
	local event = ShieldModel.Step(record.Shield, mods, dt, t)
	if event == "Depleted" then
		notifyCrew(record, "SHIELD DEPLETED", "Warning")
	elseif event == "Failed" then
		notifyCrew(record, "SHIELD GENERATOR FAILURE", "Critical")
	elseif event == "Flicker" then
		VehicleController.Notify(record.Pilot, "SHIELD UNSTABLE", "Warning")
	end
	if wasActive ~= record.Shield.Active then
		r.Writer:Set(Attributes.ShieldActive, record.Shield.Active)
		r.Writer:Set(Attributes.ShieldCooldownUntil, record.Shield.CooldownUntil)
		VehicleController.Events.ShieldChanged:Fire(record, record.Shield.Active)
	end

	-- Overheating flag changes the emergency flags / display state.
	local overheating = EngineModel.IsOverheating(record.Engine)
	if (r.Flags.OVERHEAT == true) ~= overheating then
		writeFlags(record, true)
	end

	-- Limits.
	local correcting = t < r.CorrectingUntil
	local canMove = Rules.CanMove(record.Power, record.Motion, record.Pilot ~= nil, correcting, record.OpMode)
	local speedLimit, turnLimit = Rules.MovementLimits({
		MoveMode = record.MoveMode,
		Crouch = record.Crouch,
		OpMode = record.OpMode,
		SpeedMultiplier = record.Effects.SpeedMultiplier,
		TurnMultiplier = record.Effects.TurnMultiplier,
		Derate = EngineModel.SpeedDerate(record.Engine),
		CanMove = canMove,
	})
	r.SpeedLimit = speedLimit
	r.TurnLimit = turnLimit
	r.Writer:SetContinuous(Attributes.SpeedLimit, speedLimit, 0.1)
	r.Writer:SetContinuous(Attributes.TurnLimit, turnLimit, 0.5)

	stepGuard(record, r, t, dt)
	-- A running walker without a pilot (pilot left mid-air) shuts itself down once landed.
	if record.Power == "OPERATIONAL" and not record.Pilot and Motion.IsGroundState(record.Motion) then
		VehicleController.SetPower(record, "SHUTTING_DOWN")
	end
	applyOwnership(record)

	-- Distance travelled while piloted (statistics), reported once per second.
	local position = record.Root.Position
	if record.Pilot and r.LastPosition then
		local delta = position - (r.LastPosition :: Vector3)
		r.MovedDistance += Vector3.new(delta.X, 0, delta.Z).Magnitude
	end
	r.LastPosition = position
	r.MovedTimer += dt
	if r.MovedTimer >= 1 then
		if record.Pilot and r.MovedDistance > 0 then
			local clamped = math.min(r.MovedDistance, Config.Progression.MaxDistancePerSecond * r.MovedTimer)
			VehicleController.Events.Moved:Fire(record, clamped)
		end
		r.MovedDistance = 0
		r.MovedTimer = 0
	end

	-- Continuous attributes (flushed at AttributeRate).
	local w = r.Writer
	w:SetContinuous(Attributes.EngineTemp, record.Engine.Temp, CONTINUOUS_EPSILON.EngineTemp)
	w:SetContinuous(Attributes.EnginePower, record.Engine.Power, CONTINUOUS_EPSILON.EnginePower)
	w:SetContinuous(Attributes.EngineLoad, record.Engine.Load, CONTINUOUS_EPSILON.EngineLoad)
	w:SetContinuous(Attributes.Heat, record.Heat.Heat, CONTINUOUS_EPSILON.Heat)
	w:SetContinuous(Attributes.ShieldEnergy, record.Shield.Energy, CONTINUOUS_EPSILON.ShieldEnergy)
	w:Set(Attributes.ShieldMax, math.floor(ShieldModel.MaxEnergy(mods) + 0.5))
	w:Set(Attributes.ShieldFailed, record.Shield.Failed)
	w:Set(Attributes.Overheated, record.Heat.Overheated)
	writeState(record)
end

local function heartbeat(dt: number)
	local t = now()
	for record, r in runtime do
		local ok, err = pcall(stepRecord, record, r, t, dt)
		if not ok then
			warn("[Walker] VehicleController step failed for " .. tostring(record.Id) .. ": " .. tostring(err))
		end
	end
	attributeTimer += dt
	if attributeTimer >= 1 / Config.Network.AttributeRate then
		attributeTimer = 0
		for _, r in runtime do
			r.Writer:Flush()
		end
	end
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

function VehicleController.Init(registry: { [string]: any })
	services = registry
end

function VehicleController.Start()
	notifyRemote = Remotes.GetEvent(Remotes.Notify)
	fxRemote = Remotes.GetEvent(Remotes.Fx)

	local registry = services.WalkerRegistry
	registry.Added:Connect(register)
	registry.Removed:Connect(unregister)
	for _, record in registry.All() do
		register(record)
	end

	Players.PlayerRemoving:Connect(function(player)
		local record = registry.ByPilot(player)
		if record then
			VehicleController.Unboard(record, nil)
		end
	end)
	-- A pilot who dies is ejected (the walker shuts itself down).
	local function watchCharacter(player: Player, character: Model)
		local humanoid = character:WaitForChild("Humanoid", 10)
		if humanoid and humanoid:IsA("Humanoid") then
			humanoid.Died:Connect(function()
				local record = registry.ByPilot(player)
				if record then
					VehicleController.Unboard(record, nil)
				end
			end)
		end
	end
	local function track(player: Player)
		player:SetAttribute(Attributes.PlayerPiloting, "")
		player.CharacterAdded:Connect(function(character)
			watchCharacter(player, character)
		end)
		if player.Character then
			task.spawn(watchCharacter, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(track)
	for _, player in Players:GetPlayers() do
		track(player)
	end

	RunService.Heartbeat:Connect(heartbeat)
end

-- Test hook: the runtime entry exists for a registered record.
function VehicleController.IsRegistered(record: WalkerRecord): boolean
	return runtime[record] ~= nil
end

local _ = HeatModel
return VehicleController
