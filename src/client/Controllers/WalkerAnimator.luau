--!strict
-- Animates every walker this client can see by setting Motor6D.Transform each
-- frame (RunService.PreSimulation): procedural gait with world-anchored feet
-- (Sim/GaitPlanner), digitigrade leg IK (Sim/LegIK + Animation/LegSolve), body
-- pose for every state (Animation/BodyPose: deploy fold, startup rise,
-- shutdown settle, crouch, jump, landing, destruction collapse, slopes, limp),
-- hydraulic pistons, and gun aim. Distant walkers update at a reduced rate.
--
-- The visual hull is placed relative to the ground under the walker (not the
-- physics root), so crouching / squatting / settling are drawn once, however
-- the root is driven. While airborne it follows the root.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Attributes = require(Shared:WaitForChild("Attributes"))
local ComponentModel = require(Shared:WaitForChild("Sim"):WaitForChild("ComponentModel"))
local GaitPlanner = require(Shared.Sim:WaitForChild("GaitPlanner"))
local LegIK = require(Shared.Sim:WaitForChild("LegIK"))
local Spring = require(Shared:WaitForChild("Util"):WaitForChild("Spring"))
local Signal = require(Shared.Util:WaitForChild("Signal"))
local RigBuilder = require(Shared:WaitForChild("Rig"):WaitForChild("RigBuilder"))
local Manifest = require(Shared.Rig:WaitForChild("RigManifest"))

local Client = script.Parent.Parent
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local Animation = script.Parent:WaitForChild("Animation")
local BodyPose = require(Animation:WaitForChild("BodyPose"))
local Frames = require(Animation:WaitForChild("Frames"))
local GaitParams = require(Animation:WaitForChild("GaitParams"))
local GroundProbe = require(Animation:WaitForChild("GroundProbe"))
local LegSolve = require(Animation:WaitForChild("LegSolve"))
local Lod = require(Animation:WaitForChild("Lod"))
local Pistons = require(Animation:WaitForChild("Pistons"))
local FootstepThrottle = require(Animation:WaitForChild("FootstepThrottle"))

type Side = "Left" | "Right"
local SIDES: { Side } = { "Left", "Right" }

local WalkerAnimator = {}
WalkerAnimator.Footstep = Signal.new() -- (model, side, position, normal, material, water, landing)

type State = {
	Model: Model,
	Rig: RigBuilder.Rig,
	Scale: number,
	Planner: GaitPlanner.GaitPlanner,
	LegRigs: { [Side]: LegIK.LegRig },
	Blend: GaitParams.Blend,
	Crouch: number,
	Settle: number,
	GroundY: number?,
	LastYaw: number?,
	YawRate: number,
	LastForwardSpeed: number,
	AccelPitch: number,
	Landing: Spring.Spring1,
	ReachDrop: number,
	Asymmetry: number,
	HealthDirty: boolean,
	GunYaw: number,
	GunPitch: number,
	Accumulator: number,
	Throttle: FootstepThrottle.Throttle,
	MaxFoldDrop: number,
	PrevMotion: string,
	GunWorld: CFrame?,
	Connections: { RBXScriptConnection },
}

local controllers: { [string]: any } = {}
local states: { [Model]: State } = {}
local localPlayer = Players.LocalPlayer
local HULL_PIVOT = Manifest.Segments.Hull.Pivot
local ANCHORS = Manifest.Anchors :: { [string]: Vector3 }
local ROOT_OFFSET = Config.Rig.RootOffset

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function numberAttr(model: Model, name: string, default: number): number
	local v = model:GetAttribute(name)
	return if type(v) == "number" and v == v then v else default
end

local function stringAttr(model: Model, name: string, default: string): string
	local v = model:GetAttribute(name)
	return if type(v) == "string" then v else default
end

local function computeAsymmetry(model: Model): number
	local health: ComponentModel.Health = {}
	for _, c in Config.Components.Order do
		health[c] = numberAttr(model, Attributes.Health(c), (Config.Components.MaxHealth :: any)[c])
	end
	return ComponentModel.Effects(health).StepAsymmetry
end

local function probe(origin: Vector3, direction: Vector3): GaitPlanner.Hit?
	local hit = GroundProbe.Cast(origin, direction)
	if not hit then
		return nil
	end
	return { Position = hit.Position, Normal = hit.Normal, Material = hit.Material, Water = hit.Water }
end

local function createState(model: Model): State?
	local rig = RigBuilder.FromModel(model)
	if not rig then
		return nil
	end
	local scale = rig.Scale
	local legRigs = { Left = LegIK.BuildRig("Left", scale), Right = LegIK.BuildRig("Right", scale) }
	local planner = GaitPlanner.new(Manifest.Anchors.LeftSole * scale, Manifest.Anchors.RightSole * scale, probe)
	local foldLimit = Config.Animation.DeployFoldDepth * Config.Rig.StandHeight * scale
	local maxFold = math.min(BodyPose.MaxFoldDrop(LegIK.Solve, legRigs.Left, foldLimit), BodyPose.MaxFoldDrop(LegIK.Solve, legRigs.Right, foldLimit))
	local state: State = {
		Model = model,
		Rig = rig,
		Scale = scale,
		Planner = planner,
		LegRigs = legRigs,
		Blend = GaitParams.NewBlend(stringAttr(model, Attributes.MoveMode, Config.Movement.DefaultMode)),
		Crouch = if model:GetAttribute(Attributes.Crouch) == true then 1 else 0,
		Settle = 1,
		GroundY = nil,
		LastYaw = nil,
		YawRate = 0,
		LastForwardSpeed = 0,
		AccelPitch = 0,
		Landing = Spring.new(0, 9, 0.45),
		ReachDrop = 0,
		Asymmetry = computeAsymmetry(model),
		HealthDirty = false,
		GunYaw = numberAttr(model, Attributes.AimYaw, 0),
		GunPitch = numberAttr(model, Attributes.AimPitch, 0),
		Accumulator = 0,
		Throttle = FootstepThrottle.new(Config.Audio.MaxFootstepRate, 3),
		MaxFoldDrop = maxFold,
		PrevMotion = stringAttr(model, Attributes.MotionState, "IDLE"),
		GunWorld = nil,
		Connections = {},
	}
	table.insert(state.Connections, model.AttributeChanged:Connect(function(name)
		if string.sub(name, 1, #Attributes.HealthPrefix) == Attributes.HealthPrefix then
			state.HealthDirty = true
		end
	end))
	return state
end

local function removeState(model: Model)
	local state = states[model]
	if not state then
		return
	end
	for _, c in state.Connections do
		c:Disconnect()
	end
	-- Leave the walker in its rest pose.
	for _, motor in state.Rig.Motors do
		if motor.Parent then
			motor.Transform = CFrame.identity
		end
	end
	states[model] = nil
end

local function isLocalPilot(model: Model): boolean
	return numberAttr(model, Attributes.PilotUserId, 0) == localPlayer.UserId
end

-- Gun aim for this walker (local, responsive aim for our own walker).
local function gunAim(state: State, dt: number): (number, number)
	local model = state.Model
	local targetYaw: number, targetPitch: number
	local weapon: any = controllers.WeaponController
	if isLocalPilot(model) and weapon and type(weapon.Aim) == "function" then
		local aim = (weapon.Aim :: any)()
		targetYaw, targetPitch = aim.GunYaw, aim.GunPitch
	else
		targetYaw = numberAttr(model, Attributes.AimYaw, 0)
		targetPitch = numberAttr(model, Attributes.AimPitch, 0)
	end
	local power = stringAttr(model, Attributes.PowerState, "STANDBY")
	if power ~= "OPERATIONAL" then
		targetYaw, targetPitch = 0, if power == "DESTROYED" then -math.rad(Config.Rig.GunPitchDown) else 0
	end
	local rate = math.rad(Config.Rig.GunTurnSpeed) * dt
	state.GunYaw += math.clamp(targetYaw - state.GunYaw, -rate, rate)
	state.GunPitch += math.clamp(targetPitch - state.GunPitch, -rate, rate)
	return state.GunYaw, state.GunPitch
end

local function animate(state: State, dt: number, full: boolean)
	local model = state.Model
	local rig = state.Rig
	local root = rig.Root
	if not root.Parent then
		return
	end
	local scale = state.Scale
	local t = now()
	local power = stringAttr(model, Attributes.PowerState, "STANDBY")
	local motion = stringAttr(model, Attributes.MotionState, "IDLE")
	local powerElapsed = t - numberAttr(model, Attributes.StateChangedAt, t)
	local motionElapsed = t - numberAttr(model, Attributes.MotionChangedAt, t)
	local stage = stringAttr(model, Attributes.SequenceStage, "")

	if state.HealthDirty then
		state.HealthDirty = false
		state.Asymmetry = computeAsymmetry(model)
	end

	-- Body frame: yaw-only frame at the model origin (ground under the hips).
	local rootCF = root.CFrame
	local origin = rootCF * CFrame.new(-ROOT_OFFSET * scale)
	local yaw = Frames.Yaw(rootCF)
	local airborne = motion == "AIRBORNE"
	local rideGround = origin.Position.Y
	local below = GroundProbe.Below(origin.Position + Vector3.new(0, ROOT_OFFSET.Y * scale, 0), ROOT_OFFSET.Y * scale + 30)
	local groundY = if below then below.Position.Y else rideGround
	if airborne or not below then
		groundY = rideGround
	end
	if state.GroundY == nil or math.abs((state.GroundY :: number) - groundY) > 12 then
		state.GroundY = groundY
	else
		state.GroundY = Spring.Approach(state.GroundY :: number, groundY, 14, dt)
	end
	local frame = CFrame.new(origin.Position.X, state.GroundY :: number, origin.Position.Z) * CFrame.Angles(0, yaw, 0)

	-- Velocity / turn / acceleration.
	local velocity = root.AssemblyLinearVelocity
	local flat = Vector3.new(velocity.X, 0, velocity.Z)
	if state.LastYaw then
		local dYaw = (yaw - (state.LastYaw :: number) + math.pi) % (2 * math.pi) - math.pi
		state.YawRate = Spring.Approach(state.YawRate, dYaw / math.max(dt, 1e-3), 8, dt)
	end
	state.LastYaw = yaw
	local forwardSpeed = flat:Dot(frame.LookVector)
	local accel = (forwardSpeed - state.LastForwardSpeed) / math.max(dt, 1e-3)
	state.LastForwardSpeed = forwardSpeed
	state.AccelPitch = Spring.Approach(state.AccelPitch, BodyPose.AccelPitch(accel), 6, dt)

	-- Gait parameters.
	local mode = stringAttr(model, Attributes.MoveMode, Config.Movement.DefaultMode)
	local shape = GaitParams.StepBlend(state.Blend, mode, dt)
	local crouchTarget = if model:GetAttribute(Attributes.Crouch) == true and power ~= "DESTROYED" then 1 else 0
	state.Crouch = BodyPose.StepToward(state.Crouch, crouchTarget, 0.45, dt)
	local adjusted = GaitParams.Adjust(shape, state.Crouch, scale)
	local params = GaitParams.Planner(adjusted, state.Asymmetry, scale)
	local moveFraction = math.clamp(flat.Magnitude / math.max(adjusted.Speed, 1), 0, 1)

	-- Feet.
	local locked = power ~= "OPERATIONAL"
	local events = state.Planner:Update(dt, {
		Frame = frame,
		Velocity = flat,
		Airborne = airborne,
		Locked = locked,
		Params = params :: any,
		Now = os.clock(),
	})
	for _, e in events do
		if FootstepThrottle.Allow(state.Throttle, os.clock()) then
			WalkerAnimator.Footstep:Fire(model, e.Side, e.Position, e.Normal, e.Material, e.Water, e.Landing)
		end
	end

	-- Landing spring.
	if state.PrevMotion ~= motion then
		if motion == "LANDING" then
			Spring.Impulse(state.Landing, -6 * scale)
		end
		state.PrevMotion = motion
	end
	state.Landing.Target = 0
	local landing = Spring.Step(state.Landing, dt)

	-- Body pose.
	local settleTarget = BodyPose.SettleTarget(power, stage)
	state.Settle = BodyPose.StepToward(state.Settle, settleTarget, BodyPose.SettleDuration(power), dt)
	local input = BodyPose.NeutralInput(scale)
	input.Fold = BodyPose.FoldAmount(power, powerElapsed)
	input.FoldDrop = state.MaxFoldDrop
	input.Settle = state.Settle
	input.Crouch = state.Crouch
	input.CrouchDrop = Config.Rig.CrouchDrop * scale
	input.HipDrop = adjusted.HipDrop * moveFraction
	local swing = state.Planner:SwingPhase()
	local swingSide = 0
	if state.Planner.Feet.Left.Swinging then
		swingSide = -1
	elseif state.Planner.Feet.Right.Swinging then
		swingSide = 1
	end
	input.Bob = BodyPose.Bob(swing, adjusted.BodyBob, moveFraction)
	input.Sway = BodyPose.Sway(swing, swingSide, adjusted.BodyBob, moveFraction)
	input.Prep = if motion == "JUMP_PREP" then BodyPose.JumpPrep(motionElapsed) else 0
	input.Landing = landing
	if power == "DESTROYED" then
		input.Collapse = BodyPose.Collapse(powerElapsed)
		input.CollapseSide = if state.Asymmetry < 0 then -1 else 1
	end
	if not locked and not airborne then
		local fl = frame:PointToObjectSpace(state.Planner.Feet.Left.Planted)
		local fr = frame:PointToObjectSpace(state.Planner.Feet.Right.Planted)
		local nl = frame:VectorToObjectSpace(state.Planner.Feet.Left.Normal)
		local nr = frame:VectorToObjectSpace(state.Planner.Feet.Right.Normal)
		input.SlopePitch, input.SlopeRoll = BodyPose.SlopeTilt(nl, nr, fl, fr)
	end
	input.TurnLean = if power == "OPERATIONAL" then BodyPose.TurnLean(state.YawRate) * moveFraction else 0
	input.AccelPitch = if power == "OPERATIONAL" then state.AccelPitch else 0
	input.LimpRoll = BodyPose.Limp(state.Asymmetry, moveFraction)
	if airborne then
		input.AirPitch = math.clamp(velocity.Y / 400, -0.08, 0.08)
	end
	local enginePower = numberAttr(model, Attributes.EnginePower, 0)
	if power == "OPERATIONAL" or power == "STARTING" then
		input.Vibration = math.sin(os.clock() * 47) * 0.012 * scale * enginePower
	end
	local pose = BodyPose.Compose(input)

	-- Hull world frame (relative to the ground, or the root while airborne).
	local hullWorld = frame * CFrame.new(HULL_PIVOT * scale) * BodyPose.ToCFrame(pose)

	-- Leg targets in hull space (model-rest space carried by the hull).
	local hullFrame = hullWorld * CFrame.new(-HULL_PIVOT * scale)
	local targets: { [Side]: Vector3 } = {}
	local planted: { [Side]: boolean } = {}
	local footRot: { [Side]: CFrame } = {}
	local tuck = if airborne then BodyPose.Tuck(motionElapsed, velocity.Y) else 0
	for _, side in SIDES do
		local foot = state.Planner.Feet[side]
		local legRig = state.LegRigs[side]
		local position = foot.Position
		local normalWorld = foot.CurrentNormal
		if airborne then
			-- Feet hang below the hull, tucked up mid-air.
			local rest = hullFrame:PointToWorldSpace(ANCHORS[side .. "Sole"] * scale)
			position = rest + Vector3.new(0, tuck * 3.2 * scale, -tuck * 1.2 * scale)
			normalWorld = hullFrame.UpVector
		end
		local normal = hullFrame:VectorToObjectSpace(normalWorld)
		local ankle = hullFrame:PointToObjectSpace(position) + Vector3.new(0, legRig.AnkleHeight, 0)
		targets[side] = ankle
		planted[side] = not foot.Swinging and not airborne
		local toePitch = 0
		if foot.Swinging then
			toePitch = math.sin(math.pi * foot.SwingT) * 0.25
		end
		footRot[side] = LegIK.FootRotation(normal, toePitch)
	end
	local sols, drop = LegSolve.Solve(state.LegRigs, targets, planted, 0, 2.5 * scale, power == "OPERATIONAL" and not airborne)
	state.ReachDrop = drop
	if drop > 0 then
		hullWorld = hullWorld * CFrame.new(0, -drop, 0)
	end

	-- Apply transforms.
	local motors = rig.Motors
	motors.Hull.Transform = Frames.HullTransform(rootCF, rig.RestC0.Hull, hullWorld)
	for _, side in SIDES do
		local tr = LegIK.Transforms(sols[side], footRot[side])
		motors[side .. "Thigh"].Transform = tr.Hip
		motors[side .. "Calf"].Transform = tr.Knee
		motors[side .. "Shin"].Transform = tr.Hock
		motors[side .. "Foot"].Transform = tr.Ankle
		if full then
			local top = ANCHORS[side .. "PistonTop"] * scale
			local bottom = ANCHORS[side .. "PistonBottom"] * scale
			local upper, lower = Pistons.Solve(top, bottom, state.LegRigs[side].Hip, tr.Hip)
			motors[side .. "PistonUpper"].Transform = upper
			motors[side .. "PistonLower"].Transform = lower
		end
	end
	local gy, gp = gunAim(state, dt)
	local gunTransform = CFrame.Angles(0, gy, 0) * CFrame.Angles(gp, 0, 0)
	motors.Gun.Transform = gunTransform
	state.GunWorld = hullWorld * CFrame.new((Manifest.Segments.Gun.Pivot - HULL_PIVOT) * scale) * gunTransform
end

local function onStep(dt: number)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local camCF = camera.CFrame
	local fov = math.rad(camera.FieldOfView)
	local viewport = camera.ViewportSize
	local aspect = if viewport.Y > 0 then viewport.X / viewport.Y else 1.6
	for model, state in states do
		if not model.Parent then
			removeState(model)
		else
			local position = state.Rig.Root.Position
			local isLocal = isLocalPilot(model)
			local level = Lod.Decide((position - camCF.Position).Magnitude, Lod.InView(camCF, fov, aspect, position, 14 * state.Scale), isLocal)
			if level ~= "Hold" then
				local run, step, acc = Lod.Tick(state.Accumulator, dt, Lod.Interval(level), 0.2)
				state.Accumulator = acc
				if run then
					local ok, err = pcall(animate, state, step, level == "Full")
					if not ok then
						warn("[Walker] Animator error: " .. tostring(err))
					end
				end
			end
		end
	end
end

local function track(model: Model)
	if states[model] then
		return
	end
	task.spawn(function()
		-- Wait for the (atomically streamed) model to be complete.
		for _ = 1, 100 do
			if not model.Parent then
				return
			end
			local state = createState(model)
			if state then
				states[model] = state
				return
			end
			task.wait(0.1)
		end
	end)
end

function WalkerAnimator.GunWorldCFrame(model: Model): CFrame?
	local state = states[model]
	return if state then state.GunWorld else nil
end

function WalkerAnimator.MuzzleWorldPosition(model: Model): Vector3?
	local state = states[model]
	if not state or not state.GunWorld then
		return nil
	end
	local offset = (Manifest.Anchors.Muzzle - Manifest.Segments.Gun.Pivot) * state.Scale
	return ((state.GunWorld :: CFrame):PointToWorldSpace(offset))
end

function WalkerAnimator.Init(registry: { [string]: any })
	controllers = registry
end

function WalkerAnimator.Start()
	GroundProbe.Start()
	WalkerWatcher.WalkerAdded:Connect(track)
	WalkerWatcher.WalkerRemoving:Connect(removeState)
	for _, model in WalkerWatcher.All() do
		track(model)
	end
	RunService.PreSimulation:Connect(onStep)
end

return WalkerAnimator
