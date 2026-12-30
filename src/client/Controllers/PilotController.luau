--!strict
-- Local physics drive for the walker the local player pilots (docs/ARCHITECTURE.md
-- sections 4 "Piloting" and 5). The server unanchors the walker's Root and makes
-- the pilot its network owner while OPERATIONAL, so this client simulates it:
-- every RunService.PreSimulation step sets the Root's constraints
--   Drive   (LinearVelocity, World, PerAxis force limits): forward speed, hover
--           vertical velocity, air control,
--   Upright (AlignOrientation, OneAttachment): yaw-only heading.
-- The server's movement guard bounds what this can achieve (SpeedLimit x
-- tolerance), and every command below is re-validated by the server.
--
-- Movement model
--   * Forward speed: throttle x SpeedLimit attribute (reverse x ReverseSpeedMultiplier),
--     ramped with Acceleration / Deceleration. The speed cap itself is blended over
--     ModeBlendTime when the movement mode changes, so mode switches are gradual.
--   * Heading: turn x TurnLimit attribute (deg/s), also blended.
--   * Hover: several rays under the Root footprint are averaged; the Root is held at
--     ground + StandHeight - CrouchDrop x crouchBlend - jump-prep squat, with a
--     clamped proportional vertical velocity (HoverStiffness, MaxClimbSpeed, MaxDropSpeed).
--   * Obstacles: a ledge taller than MaxStepUp or a slope steeper than MaxSlopeAngle
--     ahead, or a wall in the leg volume ahead (Blockcast), stops motion into it.
--   * Jump: the server runs JUMP_PREP (the hover squats) then AIRBORNE; on AIRBORNE
--     this applies LaunchVelocity x JumpPower upward plus ForwardBoost forward, drops
--     the vertical hover force (gravity takes over), gives reduced air control and
--     re-engages the hover early enough to absorb the landing.
--
-- It also handles the pilot actions Engine, CycleMode, Crouch, Jump, Shield, Scan
-- and Exit (Action routing table): obvious refusals get instant local feedback, the
-- rest is sent as a command and the server decides.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Attributes = require(Shared:WaitForChild("Attributes"))
local VehicleState = require(Shared:WaitForChild("State"):WaitForChild("VehicleState"))
local ComponentModel = require(Shared:WaitForChild("Sim"):WaitForChild("ComponentModel"))
local Maid = require(Shared:WaitForChild("Util"):WaitForChild("Maid"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local DriveMath = require(script.Parent:WaitForChild("Pilot"):WaitForChild("DriveMath"))
local QueryFilter = require(script.Parent:WaitForChild("Pilot"):WaitForChild("QueryFilter"))

local PilotController = {}

-- Local tuning (presentation-side physics feel; the server bounds the result).
local JUMP_PREP_SQUAT = 1.4 -- studs the Root sinks while the legs compress before a jump
local SQUAT_RELEASE_TIME = 0.15 -- seconds to rise out of the squat if a jump is cancelled
local HOVER_ACCEL_HEADROOM = 260 -- studs/s^2 of vertical authority above gravity (landing absorption)
local HORIZONTAL_AUTHORITY = 4 -- horizontal force limit = mass x this x max(Acceleration, Deceleration)
local AIR_CONTROL = 0.3 -- fraction of ground acceleration available in the air
local AIR_TURN = 0.5 -- fraction of the turn rate available in the air
local LANDING_MARGIN = 0.4 -- studs above the hover target added to the landing look-ahead
local FREEFALL_HEIGHT = 6 -- studs above the hover target before the walker free-falls (ledges)
local SPEED_SYNC_SLACK = 2.5 -- studs/s the commanded speed may lead the measured speed
local MAX_YAW_LEAD = math.rad(25) -- commanded heading may lead the actual heading by this much
local OBSTACLE_INTERVAL = 1 / 15 -- seconds between obstacle probes
local LEG_VOLUME_WIDTH = 6.2 -- studs, both legs side by side (feet at x = +-2.355)
local FOOT_REACH = 1.5 -- studs beyond the Root's front/back face the next step lands
local ACTION_DEBOUNCE = 0.2 -- seconds; ignores key bounce / double clicks per action
local LAUNCH_WINDOW = 1.0 -- seconds after JUMP_PREP's expected end that AIRBORNE still counts as a launch

-- Hover ground samples in Root space (centre + footprint), averaged.
local GROUND_SAMPLES = {
	Vector3.new(0, 0, 0),
	Vector3.new(-2.4, 0, 0.8),
	Vector3.new(2.4, 0, 0.8),
	Vector3.new(0, 0, -3.2),
	Vector3.new(0, 0, 3.2),
}
local FRONT_SAMPLE = 4
local BACK_SAMPLE = 5

local HANDLED_ACTIONS: { [string]: boolean } = {
	Engine = true,
	CycleMode = true,
	Crouch = true,
	Jump = true,
	Shield = true,
	Scan = true,
	Exit = true,
}

type Session = {
	Model: Model,
	Id: string,
	Maid: Maid.Maid,
	Root: BasePart?,
	Drive: LinearVelocity?,
	Upright: AlignOrientation?,
	NextResolve: number,
	-- drive state
	Speed: number,
	Yaw: number,
	YawInitialised: boolean,
	SpeedCap: DriveMath.Blend,
	TurnCap: DriveMath.Blend,
	Crouch: DriveMath.Blend,
	Squat: DriveMath.Blend,
	-- flight
	Flight: boolean,
	FlightStart: number,
	FlightHorizontal: Vector3,
	PendingLaunch: boolean,
	LastMotion: VehicleState.MotionState,
	JumpRequestedAt: number,
	-- ground
	GroundY: number?,
	GroundNormal: Vector3,
	SampleY: { number? },
	Grounded: boolean,
	-- obstacles
	NextObstacleCheck: number,
	BlockedForward: boolean,
	BlockedBackward: boolean,
}

local controllers: { [string]: any } = {}
local session: Session? = nil
local groundFilter = QueryFilter.new(nil, true)
local obstacleFilter = QueryFilter.new(nil, true)
local lastActionAt: { [string]: number } = {}
local started = false

-- Shared scratch tables for ground sampling (no per-frame allocation).
local hitHeights: { number } = {}
local hitNormals: { Vector3 } = {}

local function notice(text: string, level: string?)
	-- Local feedback through the same channel as server notices.
	Net.Notify:Fire("Notice", { Text = text, Level = level or "Warning", Local = true })
end

local function attributeNumber(model: Model, name: string, default: number): number
	local v = model:GetAttribute(name)
	return if type(v) == "number" then v else default
end

local function resolveParts(s: Session)
	if s.Root and s.Drive and s.Upright and s.Root.Parent then
		return
	end
	local root = s.Model.PrimaryPart or s.Model:FindFirstChild("Root")
	if not root or not root:IsA("BasePart") then
		return
	end
	local drive = root:FindFirstChild("Drive")
	local upright = root:FindFirstChild("Upright")
	if drive and drive:IsA("LinearVelocity") and upright and upright:IsA("AlignOrientation") then
		s.Root = root
		s.Drive = drive
		s.Upright = upright
		-- Make sure the per-axis limits are in effect on this (owning) client.
		drive.ForceLimitsEnabled = true
		drive.ForceLimitMode = Enum.ForceLimitMode.PerAxis
		drive.RelativeTo = Enum.ActuatorRelativeTo.World
		drive.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	end
end

local function flatForward(root: BasePart): Vector3
	local look = root.CFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-4 then
		return Vector3.new(0, 0, -1)
	end
	return flat.Unit
end

-- Averaged ground under the Root footprint. Fills s.SampleY per sample.
local function probeGround(s: Session, root: BasePart)
	local params = QueryFilter.Get(groundFilter)
	local cf = root.CFrame
	local down = Vector3.new(0, -Config.Movement.GroundProbeLength, 0)
	table.clear(hitHeights)
	table.clear(hitNormals)
	for i, offset in GROUND_SAMPLES do
		local origin = cf:PointToWorldSpace(offset)
		local result = Workspace:Raycast(origin, down, params)
		if result then
			table.insert(hitHeights, result.Position.Y)
			table.insert(hitNormals, result.Normal)
			s.SampleY[i] = result.Position.Y
		else
			s.SampleY[i] = nil
		end
	end
	local y, normal = DriveMath.AverageGround(hitHeights, hitNormals)
	s.GroundY = y
	s.GroundNormal = normal
end

-- Is motion along `moveDir` blocked? Ground-ahead ledge/slope check plus a
-- leg-volume shapecast for walls.
local function blockedToward(s: Session, root: BasePart, moveDir: Vector3, speedAbs: number): boolean
	local groundY = s.GroundY
	if groundY == nil then
		return false
	end
	local cfg = Config.Movement
	local halfLength = Config.Rig.RootSize.Z / 2
	local groundParams = QueryFilter.Get(groundFilter)
	local position = root.Position

	-- 1) Ground where the next step lands, compared with the ground under the
	--    leading edge of the body (a local rise, so stairs and slopes within the
	--    limits stay walkable).
	local isForward = moveDir:Dot(flatForward(root)) > 0
	local edgeY = s.SampleY[if isForward then FRONT_SAMPLE else BACK_SAMPLE] or groundY
	local reachPoint = position + moveDir * (halfLength + FOOT_REACH)
	local reachOrigin = Vector3.new(reachPoint.X, edgeY + Config.Rig.StandHeight, reachPoint.Z)
	local ahead = Workspace:Raycast(reachOrigin, Vector3.new(0, -cfg.GroundProbeLength, 0), groundParams)
	if ahead and DriveMath.StepBlocked(edgeY, ahead.Position.Y, ahead.Normal, moveDir, cfg.MaxStepUp, cfg.MaxSlopeAngle) then
		return true
	end

	-- 2) Walls / tall ledges in the leg volume between the ground and the body.
	local bottom = groundY + 0.5
	local top = position.Y
	if top - bottom < 0.5 then
		return false
	end
	local lookahead = math.clamp(speedAbs * 0.5 + 2.5, 2.5, 12)
	local centre = Vector3.new(position.X, (top + bottom) / 2, position.Z)
	local castFrame = CFrame.lookAt(centre, centre + moveDir)
	local size = Vector3.new(LEG_VOLUME_WIDTH, top - bottom, 1)
	local obstacleParams = QueryFilter.Get(obstacleFilter)
	local hit = Workspace:Blockcast(castFrame, size, moveDir * (halfLength + lookahead), obstacleParams)
	if not hit then
		return false
	end
	-- Classify the face: walkable slope, steep slope, climbable step or wall.
	local reach = cfg.MaxStepUp + 0.5
	local beyond = hit.Position + moveDir * 0.4
	local before = hit.Position - moveDir * 0.4
	local topHit = Workspace:Raycast(beyond + Vector3.new(0, reach, 0), Vector3.new(0, -(reach + 3), 0), groundParams)
	local baseHit = Workspace:Raycast(before + Vector3.new(0, reach, 0), Vector3.new(0, -(reach + 4), 0), groundParams)
	local topY = if topHit and DriveMath.SlopeAngle(topHit.Normal) <= cfg.MaxSlopeAngle then topHit.Position.Y else nil
	local baseY = if baseHit then baseHit.Position.Y else groundY
	return DriveMath.FaceBlocks(hit.Normal, hit.Position.Y, baseY, topY, cfg.MaxStepUp, cfg.MaxSlopeAngle)
end

local function newSession(model: Model): Session
	local s: Session = {
		Model = model,
		Id = WalkerWatcher.Id(model) or "",
		Maid = Maid.new(),
		Root = nil,
		Drive = nil,
		Upright = nil,
		NextResolve = 0,
		Speed = 0,
		Yaw = 0,
		YawInitialised = false,
		SpeedCap = DriveMath.NewBlend(attributeNumber(model, Attributes.SpeedLimit, 0)),
		TurnCap = DriveMath.NewBlend(attributeNumber(model, Attributes.TurnLimit, 0)),
		Crouch = DriveMath.NewBlend(if model:GetAttribute(Attributes.Crouch) == true then 1 else 0),
		Squat = DriveMath.NewBlend(0),
		Flight = false,
		FlightStart = 0,
		FlightHorizontal = Vector3.zero,
		PendingLaunch = false,
		LastMotion = WalkerQuery.Motion(model),
		JumpRequestedAt = -math.huge,
		GroundY = nil,
		GroundNormal = Vector3.yAxis,
		SampleY = {},
		Grounded = false,
		NextObstacleCheck = 0,
		BlockedForward = false,
		BlockedBackward = false,
	}
	s.Maid:Add(model:GetAttributeChangedSignal(Attributes.MotionState):Connect(function()
		local motion = WalkerQuery.Motion(model)
		if motion == "AIRBORNE" then
			local expectedLaunch = s.JumpRequestedAt + Config.Jump.PrepTime + LAUNCH_WINDOW
			if s.LastMotion == "JUMP_PREP" or os.clock() <= expectedLaunch then
				s.PendingLaunch = true
			end
		end
		s.LastMotion = motion
	end))
	return s
end

local function endSession()
	local s = session
	if not s then
		return
	end
	session = nil
	s.Maid:Destroy()
end

local function beginSession(model: Model)
	endSession()
	local s = newSession(model)
	session = s
	local walkersFolder = WalkerQuery.Folder()
	QueryFilter.SetExtras(groundFilter, if walkersFolder then { walkersFolder } else { model })
	QueryFilter.SetExtras(obstacleFilter, { model })
	resolveParts(s)
end

-- Neutralises the drive locally (no input, no hover) when we do not control it.
local function idleDrive(s: Session)
	s.Speed = 0
	s.Flight = false
	s.PendingLaunch = false
	s.YawInitialised = false
	s.Grounded = false
	local drive = s.Drive
	if drive then
		drive.VectorVelocity = Vector3.zero
	end
end

local function step(dt: number)
	local s = session
	if not s or s.Model.Parent == nil then
		return
	end
	local now = os.clock()
	if not (s.Root and s.Drive and s.Upright and (s.Root :: BasePart).Parent) then
		if now < s.NextResolve then
			return
		end
		s.NextResolve = now + 0.5
		resolveParts(s)
		if not s.Root then
			return
		end
	end
	local root = s.Root :: BasePart
	local drive = s.Drive :: LinearVelocity
	local upright = s.Upright :: AlignOrientation
	local model = s.Model

	local power = WalkerQuery.Power(model)
	local motion = WalkerQuery.Motion(model)
	if power ~= VehicleState.Power.OPERATIONAL or root.Anchored then
		-- The server owns (and anchors) the walker outside OPERATIONAL.
		idleDrive(s)
		return
	end

	local cfg = Config.Movement
	local mass = root.AssemblyMass
	local gravity = Workspace.Gravity
	local position = root.Position
	local velocity = root.AssemblyLinearVelocity
	local forward = flatForward(root)
	local actualYaw = DriveMath.YawOf(forward)
	if not s.YawInitialised then
		s.Yaw = actualYaw
		s.Speed = velocity:Dot(forward)
		s.YawInitialised = true
	end

	-- Limits: server attributes, blended so mode changes are gradual.
	local opModeName = model:GetAttribute(Attributes.OpMode)
	local opMode = (Config.OpModes :: any)[if type(opModeName) == "string" then opModeName else Config.OpModes.Default]
	local opSpeedMultiplier = if type(opMode) == "table" and type(opMode.SpeedMultiplier) == "number" then opMode.SpeedMultiplier else 1
	local movementAllowed = not (type(opMode) == "table" and opMode.Movement == false)
	local crouching = model:GetAttribute(Attributes.Crouch) == true
	local speedLimit = math.max(attributeNumber(model, Attributes.SpeedLimit, 0), 0)
	if crouching then
		-- Whether or not the server's SpeedLimit already includes the crouch
		-- multiplier, the crouched speed never exceeds the crouch figure.
		local modeName = model:GetAttribute(Attributes.MoveMode)
		local mode = (cfg.Modes :: any)[if type(modeName) == "string" then modeName else cfg.DefaultMode] or cfg.Modes.Standard
		speedLimit = math.min(speedLimit, mode.Speed * cfg.CrouchSpeedMultiplier * opSpeedMultiplier)
	end
	DriveMath.SetBlendTarget(s.SpeedCap, speedLimit, cfg.ModeBlendTime)
	DriveMath.SetBlendTarget(s.TurnCap, math.max(attributeNumber(model, Attributes.TurnLimit, 0), 0), cfg.ModeBlendTime)
	DriveMath.SetBlendTarget(s.Crouch, if crouching then 1 else 0, cfg.ModeBlendTime)
	if motion == "JUMP_PREP" then
		DriveMath.SetBlendTarget(s.Squat, 1, Config.Jump.PrepTime * 0.8)
	else
		DriveMath.SetBlendTarget(s.Squat, 0, SQUAT_RELEASE_TIME)
	end
	local speedCap = DriveMath.StepBlend(s.SpeedCap, dt)
	local turnCap = DriveMath.StepBlend(s.TurnCap, dt)
	local crouchBlend = DriveMath.StepBlend(s.Crouch, dt)
	local squat = DriveMath.StepBlend(s.Squat, dt)

	-- Pilot intent.
	local input = controllers.InputController
	local intent = if input then input.Intent() else nil
	local canMove = VehicleState.CanAcceptMovement(power, motion) and movementAllowed
	local throttle = if canMove and intent then intent.Throttle else 0
	local turn = if canMove and intent then intent.Turn else 0

	-- Ground.
	probeGround(s, root)
	local groundY = s.GroundY
	local hoverTarget = if groundY
		then DriveMath.TargetHeight(groundY, Config.Rig.StandHeight, Config.Rig.CrouchDrop, crouchBlend, squat * JUMP_PREP_SQUAT)
		else nil

	-- Launch (jump take-off seen as AIRBORNE after JUMP_PREP).
	if s.PendingLaunch then
		s.PendingLaunch = false
		local jumpPower = math.clamp(attributeNumber(model, Attributes.JumpPower, 1), 0, 1)
		local horizontal = Vector3.new(velocity.X, 0, velocity.Z) + forward * Config.Jump.ForwardBoost
		local launch = horizontal + Vector3.yAxis * (Config.Jump.LaunchVelocity * jumpPower)
		root.AssemblyLinearVelocity = launch
		velocity = launch
		s.Flight = true
		s.FlightStart = now
		s.FlightHorizontal = horizontal
	end

	-- Flight state: free fall after a launch or off a tall ledge; re-engage the
	-- hover early enough for HOVER_ACCEL_HEADROOM to absorb the landing.
	if s.Flight then
		local timedOut = now - s.FlightStart > Config.Jump.MaxAirTime
		if hoverTarget and (velocity.Y <= 0 or timedOut) then
			local above = position.Y - hoverTarget
			if above <= DriveMath.LandingLookahead(velocity.Y, HOVER_ACCEL_HEADROOM, LANDING_MARGIN) or timedOut then
				s.Flight = false
				s.Speed = velocity:Dot(forward)
			end
		end
	elseif hoverTarget == nil or position.Y - hoverTarget > FREEFALL_HEIGHT then
		s.Flight = true
		s.FlightStart = now
		s.FlightHorizontal = Vector3.new(velocity.X, 0, velocity.Z)
	end
	s.Grounded = not s.Flight and groundY ~= nil and position.Y - (hoverTarget :: number) <= Config.Jump.AirborneHeightMargin

	-- Heading.
	local turnRate = turnCap * (if s.Flight then AIR_TURN else 1)
	s.Yaw = DriveMath.ClampLead(DriveMath.StepYaw(s.Yaw, turn, turnRate, dt), actualYaw, MAX_YAW_LEAD)
	upright.CFrame = CFrame.Angles(0, s.Yaw, 0)

	local horizontalForce = mass * HORIZONTAL_AUTHORITY * math.max(cfg.Acceleration, cfg.Deceleration)
	if s.Flight then
		-- Reduced air control around the launch momentum; gravity owns the vertical axis.
		local desired = forward * DriveMath.TargetSpeed(throttle, speedCap, cfg.ReverseSpeedMultiplier)
		s.FlightHorizontal = DriveMath.ApproachVector(s.FlightHorizontal, desired, cfg.Acceleration * AIR_CONTROL, dt)
		drive.VectorVelocity = s.FlightHorizontal
		drive.MaxAxesForce = Vector3.new(horizontalForce * AIR_CONTROL, 0, horizontalForce * AIR_CONTROL)
		return
	end

	-- Forward speed with obstacle stops.
	local targetSpeed = DriveMath.TargetSpeed(throttle, speedCap, cfg.ReverseSpeedMultiplier)
	local measured = velocity:Dot(forward)
	if math.abs(s.Speed) > math.abs(measured) + SPEED_SYNC_SLACK and math.sign(s.Speed) == math.sign(measured) then
		-- Physically held back (collision): do not wind the command up.
		s.Speed = measured + math.sign(s.Speed) * SPEED_SYNC_SLACK
	end
	local direction = if math.abs(targetSpeed) > 1e-3 then math.sign(targetSpeed) else math.sign(s.Speed)
	if direction ~= 0 and now >= s.NextObstacleCheck then
		s.NextObstacleCheck = now + OBSTACLE_INTERVAL
		local blocked = blockedToward(s, root, forward * direction, math.abs(s.Speed))
		if direction > 0 then
			s.BlockedForward = blocked
		else
			s.BlockedBackward = blocked
		end
	end
	local decel = cfg.Deceleration
	if (targetSpeed > 0 and s.BlockedForward) or (targetSpeed < 0 and s.BlockedBackward) then
		targetSpeed = 0
	end
	if (s.Speed > 0 and s.BlockedForward) or (s.Speed < 0 and s.BlockedBackward) then
		decel *= 2 -- stop promptly in front of the obstacle
	end
	s.Speed = DriveMath.ApproachSpeed(s.Speed, targetSpeed, cfg.Acceleration, decel, dt)

	-- Hover.
	local vertical = DriveMath.HoverVelocity(hoverTarget :: number, position.Y, cfg.HoverStiffness, cfg.MaxDropSpeed, cfg.MaxClimbSpeed)
	local horizontal = forward * s.Speed
	drive.VectorVelocity = Vector3.new(horizontal.X, vertical, horizontal.Z)
	drive.MaxAxesForce = Vector3.new(horizontalForce, mass * (gravity + HOVER_ACCEL_HEADROOM), horizontalForce)
end

-- Pilot actions -------------------------------------------------------------

local function handleAction(name: string)
	if not HANDLED_ACTIONS[name] then
		return
	end
	local s = session
	if not s or s.Model.Parent == nil or s.Id == "" then
		return
	end
	local clock = os.clock()
	if clock - (lastActionAt[name] or -math.huge) < ACTION_DEBOUNCE then
		return
	end
	lastActionAt[name] = clock

	local model = s.Model
	local id = s.Id
	local snap = WalkerQuery.Snapshot(model)
	local now = WalkerQuery.Now()
	local power = snap.Power
	local opMode = (Config.OpModes :: any)[snap.OpMode]

	if power == VehicleState.Power.DESTROYED then
		if name == "Exit" then
			Net.Command(id, "Exit", {})
		else
			notice("VEHICLE DESTROYED", "Critical")
		end
		return
	end

	if name == "Engine" then
		if power == VehicleState.Power.STANDBY then
			if snap.EngineRestartAt > now then
				notice(string.format("ENGINE RESTART LOCKOUT %dS", math.ceil(snap.EngineRestartAt - now)))
				return
			end
			if ComponentModel.Fraction(snap.Health, "Engine") < Config.Engine.MinStartCondition then
				notice("ENGINE FAILURE - START IMPOSSIBLE", "Critical")
				return
			end
			Net.Command(id, "Engine", { On = true })
		elseif power == VehicleState.Power.STARTING or power == VehicleState.Power.OPERATIONAL then
			Net.Command(id, "Engine", { On = false })
		elseif power == VehicleState.Power.SHUTTING_DOWN then
			notice("SHUTDOWN IN PROGRESS", "Info")
		else
			notice("ENGINE UNAVAILABLE WHILE " .. power)
		end
	elseif name == "CycleMode" then
		local order = Config.Movement.ModeOrder
		local index = table.find(order, snap.MoveMode :: any) or table.find(order, Config.Movement.DefaultMode) or 1
		local nextMode = order[(index % #order) + 1]
		Net.Command(id, "MoveMode", { Mode = nextMode })
	elseif name == "Crouch" then
		if power ~= VehicleState.Power.OPERATIONAL then
			notice("ENGINE OFFLINE")
			return
		end
		if VehicleState.IsAirborne(snap.Motion) then
			return
		end
		Net.Command(id, "Crouch", { On = not snap.Crouch })
	elseif name == "Jump" then
		if power ~= VehicleState.Power.OPERATIONAL then
			notice("ENGINE OFFLINE - JUMP UNAVAILABLE")
			return
		end
		if not VehicleState.CanStartJump(power, snap.Motion) then
			return -- already preparing, airborne or landing: nothing to report
		end
		if snap.JumpReadyAt > now then
			notice(string.format("JUMP COOLDOWN %.1fS", snap.JumpReadyAt - now), "Info")
			return
		end
		local effects = ComponentModel.Effects(snap.Health)
		if not effects.JumpAvailable then
			notice("LEG DAMAGE - JUMP UNAVAILABLE", "Critical")
			return
		end
		if type(opMode) == "table" and opMode.Movement == false then
			notice("MOVEMENT LOCKED IN " .. string.upper(snap.OpMode) .. " MODE")
			return
		end
		s.JumpRequestedAt = clock
		Net.Command(id, "Jump", {})
	elseif name == "Shield" then
		if snap.ShieldActive then
			Net.Command(id, "Shield", { On = false })
			return
		end
		if power ~= VehicleState.Power.OPERATIONAL then
			notice("ENGINE OFFLINE - SHIELD UNAVAILABLE")
			return
		end
		if snap.ShieldFailed then
			notice("SHIELD GENERATOR FAILURE", "Critical")
			return
		end
		if type(opMode) == "table" and opMode.Shield == false then
			notice("SHIELD UNAVAILABLE IN " .. string.upper(snap.OpMode) .. " MODE")
			return
		end
		if snap.ShieldCooldownUntil > now then
			notice(string.format("SHIELD RECHARGING %.1fS", snap.ShieldCooldownUntil - now), "Info")
			return
		end
		if snap.ShieldEnergy < Config.Shield.MinActivateEnergy then
			notice("SHIELD ENERGY TOO LOW", "Info")
			return
		end
		Net.Command(id, "Shield", { On = true })
	elseif name == "Scan" then
		if power ~= VehicleState.Power.OPERATIONAL then
			notice("ENGINE OFFLINE - SCAN UNAVAILABLE")
			return
		end
		if type(opMode) == "table" and opMode.Scan == false then
			notice("SCAN UNAVAILABLE IN " .. string.upper(snap.OpMode) .. " MODE")
			return
		end
		if snap.ScanUntil > now then
			notice("SCAN ALREADY ACTIVE", "Info")
			return
		end
		if snap.ScanReadyAt > now then
			notice(string.format("SCAN COOLDOWN %dS", math.ceil(snap.ScanReadyAt - now)), "Info")
			return
		end
		Net.Command(id, "Scan", {})
	elseif name == "Exit" then
		if not VehicleState.CanPilotExit(power) then
			notice("SHUT DOWN THE ENGINE BEFORE EXITING")
			return
		end
		Net.Command(id, "Exit", {})
	end
end

-- Lifecycle -----------------------------------------------------------------

function PilotController.Init(registry: { [string]: any })
	controllers = registry
end

function PilotController.Start()
	if started then
		return
	end
	started = true
	WalkerWatcher.PilotChanged:Connect(function(model: Model?)
		if model then
			beginSession(model)
		else
			endSession()
		end
	end)
	local current = WalkerWatcher.Piloted()
	if current then
		beginSession(current)
	end
	WalkerWatcher.WalkerRemoving:Connect(function(model: Model)
		if session and session.Model == model then
			endSession()
		end
	end)
	RunService.PreSimulation:Connect(step)
	local input = controllers.InputController
	if input and input.Action then
		input.Action:Connect(handleAction)
	end
end

-- Velocity of the piloted walker from the local simulation (world space,
-- studs/s). Zero when not piloting.
function PilotController.LocalVelocity(): Vector3
	local s = session
	if s and s.Root and s.Root.Parent then
		return s.Root.AssemblyLinearVelocity
	end
	return Vector3.zero
end

-- True while the piloted walker is standing on the hover (not jumping or falling).
function PilotController.Grounded(): boolean
	local s = session
	return s ~= nil and s.Grounded
end

return PilotController
