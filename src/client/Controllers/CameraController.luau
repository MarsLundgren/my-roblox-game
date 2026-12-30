--!strict
-- Pilot cameras (docs/SPEC.md 1.3, 6, 19; docs/ARCHITECTURE.md section 5).
--
-- While the local player pilots a walker the camera is Scriptable and driven
-- here, after the default camera's render step:
--   External : orbits the walker (yaw relative to the hull, so A/D turning carries
--              the camera round) with the mouse (LockCenter unless cursor mode) or
--              the right stick; distance / height / smoothing / sensitivity from the
--              pilot settings, pitch limits, collision pull-in.
--   Cockpit  : at the rig's EyePoint (falls back to the pilot's head), looking along
--              the animated hull (so the walker's mechanical motion is felt) within
--              CockpitYawLimit / CockpitPitchLimit; the pilot's head and accessories
--              are hidden locally.
-- Switching modes, boarding and exiting blend smoothly over TransitionTime.
-- Shake(amount) adds decaying noise scaled by the CameraShake setting; own
-- footsteps, landings, firing and hits on the own walker shake automatically.
-- Fast mode widens the field of view while moving. AimRay() is the ray the
-- weapon and targeting systems aim along (screen centre, or the cursor in
-- cursor mode), computed from the un-shaken camera so shake never moves the aim.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Attributes = require(Shared:WaitForChild("Attributes"))
local Maid = require(Shared:WaitForChild("Util"):WaitForChild("Maid"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))
local RigBuilder = require(Shared:WaitForChild("Rig"):WaitForChild("RigBuilder"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local CameraMath = require(script.Parent:WaitForChild("Camera"):WaitForChild("CameraMath"))
local QueryFilter = require(script.Parent:WaitForChild("Pilot"):WaitForChild("QueryFilter"))

local CameraController = {}

export type Mode = "External" | "Cockpit"

local RENDER_STEP_NAME = "WalkerPilotCamera"
local RENDER_PRIORITY = Enum.RenderPriority.Camera.Value + 1
local MOUSE_RADIANS_PER_PIXEL = math.rad(0.32) -- at MouseSensitivity 1
local STICK_RADIANS_PER_SECOND = math.rad(220) -- right stick full deflection at sensitivity 1
local STICK_DEADZONE = 0.15
local DEFAULT_EXTERNAL_PITCH = math.rad(-10)
local COLLISION_PADDING = 0.8
local MIN_CAMERA_DISTANCE = 4
local PULL_OUT_RATE = 4 -- 1/s ease-out after an obstruction clears
local SHAKE_MAX_ANGLE = 2.4 -- degrees at full trauma
local SHAKE_MAX_OFFSET = 0.35 -- studs at full trauma (external camera)
local SHAKE_DECAY = 1.7 -- trauma per second
local FAST_FOOTSTEP_SHAKE = 1.35 -- Fast mode: slightly stronger camera feedback
local FOV_RATE = 4 -- 1/s
local HULL_FOLLOW_RATE_MIN = 6 -- 1/s; heading follow is never softer than this

type Session = {
	Model: Model,
	Id: string,
	Maid: Maid.Maid,
	Root: BasePart?,
	Eye: Attachment?,
	NextResolve: number,
}

local controllers: { [string]: any } = {}
local camera: Camera = Workspace.CurrentCamera
local active = false
local session: Session? = nil
local mode: Mode = "External"
local externalYaw = 0
local externalPitch = DEFAULT_EXTERNAL_PITCH
local cockpitYaw = 0
local cockpitPitch = 0
local hullYaw = 0
local pivot = Vector3.zero
local distance = 30
local trauma = 0
local fov = Config.Camera.BaseFov
local transitionFrom: CFrame? = nil
local transitionFromFov = Config.Camera.BaseFov
local transitionT = 1
local aimFrame: CFrame? = nil -- un-shaken output frame of the last render step
local renderedFrame: CFrame? = nil -- shaken frame actually written to the camera
local stick = Vector2.zero
local savedFov: number? = nil
local hiddenParts: { [Instance]: boolean } = {}
local collisionFilter = QueryFilter.new(nil, true)
local started = false

local function setting(key: string, default: number): number
	local settings = controllers.SettingsController
	local value = if settings then settings.Get(key) else nil
	return if type(value) == "number" then value else default
end

local function cursorFree(): boolean
	local input = controllers.InputController
	return input ~= nil and input.CursorMode() == true
end

local function resolveSession(s: Session)
	if s.Root and s.Root.Parent and s.Eye and s.Eye.Parent then
		return
	end
	-- Missing pieces (still streaming in, or a model without an eye point):
	-- retry at most twice a second instead of every frame.
	local now = os.clock()
	if now < s.NextResolve then
		return
	end
	s.NextResolve = now + 0.5
	local root = s.Model.PrimaryPart or s.Model:FindFirstChild("Root")
	s.Root = if root and root:IsA("BasePart") then root else nil
	local ok, rig = pcall(RigBuilder.FromModel, s.Model)
	if ok and rig and rig.EyePoint then
		s.Eye = rig.EyePoint
	else
		local eye = s.Model:FindFirstChild("EyePoint", true)
		s.Eye = if eye and eye:IsA("Attachment") then eye else nil
	end
end

-- Local character visibility (cockpit view) ------------------------------------

local function setLocalTransparency(instance: Instance, value: number)
	if instance:IsA("BasePart") then
		instance.LocalTransparencyModifier = value
	elseif instance:IsA("Decal") then
		instance.LocalTransparencyModifier = value
	end
end

local function setCharacterHidden(hidden: boolean)
	if not hidden then
		for part in hiddenParts do
			if part.Parent then
				setLocalTransparency(part, 0)
			end
		end
		table.clear(hiddenParts)
		return
	end
	if next(hiddenParts) ~= nil then
		-- Already collected: re-apply every frame (default scripts may reset it).
		for part in hiddenParts do
			setLocalTransparency(part, 1)
		end
		return
	end
	local character = Players.LocalPlayer.Character
	if not character then
		return
	end
	local head = character:FindFirstChild("Head")
	if head and head:IsA("BasePart") then
		hiddenParts[head] = true
		for _, child in head:GetChildren() do
			if child:IsA("Decal") then
				hiddenParts[child] = true
			end
		end
	end
	for _, child in character:GetChildren() do
		if child:IsA("Accessory") then
			local handle = child:FindFirstChild("Handle")
			if handle and handle:IsA("BasePart") then
				hiddenParts[handle] = true
			end
		end
	end
	for part in hiddenParts do
		setLocalTransparency(part, 1)
	end
end

-- Mode / transitions -------------------------------------------------------------

local function beginTransition()
	transitionFrom = renderedFrame or camera.CFrame
	transitionFromFov = camera.FieldOfView
	transitionT = 0
end

local function setMode(newMode: Mode)
	if newMode ~= "External" and newMode ~= "Cockpit" then
		return
	end
	if newMode == mode then
		return
	end
	-- Carry the view direction across (both are hull-relative).
	if newMode == "Cockpit" then
		cockpitYaw, cockpitPitch = CameraMath.ClampCockpit(
			CameraMath.WrapAngle(externalYaw),
			externalPitch,
			Config.Camera.CockpitYawLimit,
			Config.Camera.CockpitPitchLimit
		)
	else
		externalYaw = cockpitYaw
		externalPitch = CameraMath.ClampPitch(cockpitPitch, Config.Camera.ExternalPitchMin, Config.Camera.ExternalPitchMax)
		setCharacterHidden(false)
	end
	mode = newMode
	if active then
		beginTransition()
	end
end

-- Per-frame update -------------------------------------------------------------

local function hullYawOf(root: BasePart): number
	local look = root.CFrame.LookVector
	return math.atan2(-look.X, -look.Z)
end

local function externalTarget(root: BasePart, dt: number): (CFrame, Vector3)
	local smoothing = setting("CameraSmoothing", 0.55)
	local rate = CameraMath.FollowRate(smoothing)
	local alpha = CameraMath.Alpha(rate, dt)
	hullYaw += CameraMath.WrapAngle(hullYawOf(root) - hullYaw) * CameraMath.Alpha(math.max(rate, HULL_FOLLOW_RATE_MIN), dt)
	local rawPivot = root.Position + Vector3.new(0, setting("CameraHeight", 7), 0)
	pivot = pivot:Lerp(rawPivot, alpha)
	local rotation = CameraMath.ViewRotation(hullYaw + externalYaw, externalPitch)

	-- Collision pull-in from the pivot towards the desired camera position.
	local desired = setting("CameraDistance", 30)
	local params = QueryFilter.Get(collisionFilter)
	local back = -rotation.LookVector * desired
	local hit = Workspace:Raycast(pivot, back, params)
	local allowed = CameraMath.CollisionDistance(desired, if hit then hit.Distance else nil, COLLISION_PADDING, MIN_CAMERA_DISTANCE)
	distance = CameraMath.ApproachDistance(distance, allowed, PULL_OUT_RATE, dt)
	return CameraMath.OrbitCFrame(pivot, rotation, distance), pivot
end

local function cockpitTarget(s: Session, root: BasePart): (CFrame, Vector3)
	local base: CFrame
	local eye = s.Eye
	if eye and eye.Parent then
		base = eye.WorldCFrame
	else
		-- No eye point: use the pilot's head with the hull's heading.
		local character = Players.LocalPlayer.Character
		local head = character and character:FindFirstChild("Head")
		local position = if head and head:IsA("BasePart") then head.Position else root.Position + Vector3.new(0, 3, 0)
		base = CFrame.new(position) * CFrame.Angles(0, hullYawOf(root), 0)
	end
	hullYaw = hullYawOf(root)
	local position = base:PointToWorldSpace(Vector3.new(0, Config.Camera.CockpitHeightOffset, -Config.Camera.CockpitForwardOffset))
	local look = base.Rotation * CFrame.Angles(0, cockpitYaw, 0) * CFrame.Angles(cockpitPitch, 0, 0)
	pivot = position
	return CFrame.new(position) * look, position
end

local function applyLook(dt: number)
	local delta = Vector2.zero
	if not cursorFree() then
		local mouse = UserInputService:GetMouseDelta()
		delta += mouse * MOUSE_RADIANS_PER_PIXEL
	end
	if stick.Magnitude > STICK_DEADZONE then
		local scaled = stick * ((stick.Magnitude - STICK_DEADZONE) / (1 - STICK_DEADZONE) / stick.Magnitude)
		-- Stick up looks up (screen Y is inverted relative to the stick).
		delta += Vector2.new(scaled.X, -scaled.Y) * STICK_RADIANS_PER_SECOND * dt
	end
	if delta.Magnitude == 0 then
		return
	end
	local sensitivity = setting("MouseSensitivity", 1)
	if mode == "Cockpit" then
		cockpitYaw, cockpitPitch = CameraMath.ApplyLookDelta(cockpitYaw, cockpitPitch, delta, sensitivity)
		cockpitYaw, cockpitPitch =
			CameraMath.ClampCockpit(cockpitYaw, cockpitPitch, Config.Camera.CockpitYawLimit, Config.Camera.CockpitPitchLimit)
	else
		externalYaw, externalPitch = CameraMath.ApplyLookDelta(externalYaw, externalPitch, delta, sensitivity)
		externalYaw = CameraMath.WrapAngle(externalYaw)
		externalPitch = CameraMath.ClampPitch(externalPitch, Config.Camera.ExternalPitchMin, Config.Camera.ExternalPitchMax)
	end
end

local function updateMouse()
	local free = cursorFree()
	local behavior = if free then Enum.MouseBehavior.Default else Enum.MouseBehavior.LockCenter
	if UserInputService.MouseBehavior ~= behavior then
		UserInputService.MouseBehavior = behavior
	end
	if UserInputService.MouseIconEnabled ~= free then
		UserInputService.MouseIconEnabled = free
	end
end

local function render(dt: number)
	local s = session
	if not active or not s then
		return
	end
	resolveSession(s)
	local root = s.Root
	if not root or not root.Parent then
		return
	end
	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	updateMouse()
	applyLook(dt)

	local target: CFrame
	local focus: Vector3
	if mode == "Cockpit" then
		target, focus = cockpitTarget(s, root)
	else
		target, focus = externalTarget(root, dt)
	end

	-- Field of view: Fast mode boost while moving.
	local model = s.Model
	local moveMode = model:GetAttribute(Attributes.MoveMode)
	local pilot = controllers.PilotController
	local velocity: Vector3 = if pilot then pilot.LocalVelocity() else root.AssemblyLinearVelocity
	local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local fastSpeed = Config.Movement.Modes.Fast.Speed
	local targetFov = CameraMath.FovTarget(Config.Camera.BaseFov, Config.Camera.FastModeFovBoost, moveMode == "Fast", horizontalSpeed / fastSpeed)
	fov += (targetFov - fov) * CameraMath.Alpha(FOV_RATE, dt)

	-- Transition blend.
	local output = target
	local outputFov = fov
	if transitionT < 1 and transitionFrom then
		transitionT = math.min(1, transitionT + dt / math.max(Config.Camera.TransitionTime, 1e-3))
		local e = CameraMath.Ease(transitionT)
		output = (transitionFrom :: CFrame):Lerp(target, e)
		outputFov = transitionFromFov + (fov - transitionFromFov) * e
	end
	aimFrame = output

	-- Shake (presentation only; AimRay uses the un-shaken frame).
	trauma = CameraMath.DecayTrauma(trauma, SHAKE_DECAY, dt)
	if trauma > 0 then
		local t = os.clock()
		local pitch, yaw, roll = CameraMath.ShakeAngles(trauma, t, SHAKE_MAX_ANGLE)
		local offset = Vector3.zero
		if mode == "External" then
			offset = Vector3.new(CameraMath.Noise(t, 4), CameraMath.Noise(t, 5), 0) * (trauma * SHAKE_MAX_OFFSET)
		end
		output = output * CFrame.new(offset) * CFrame.Angles(pitch, yaw, roll)
	end

	camera.CFrame = output
	camera.Focus = CFrame.new(focus)
	camera.FieldOfView = outputFov
	renderedFrame = output

	-- Hide the pilot's head once the view is (mostly) inside the cockpit.
	if mode == "Cockpit" and transitionT >= 0.5 then
		setCharacterHidden(true)
	end
end

-- Session lifecycle ------------------------------------------------------------

local function restoreDefaultCamera()
	RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	setCharacterHidden(false)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
	camera.CameraType = Enum.CameraType.Custom
	local character = Players.LocalPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		camera.CameraSubject = humanoid
	end
	if savedFov then
		camera.FieldOfView = savedFov
		savedFov = nil
	end
	aimFrame = nil
	renderedFrame = nil
end

local function endSession()
	local s = session
	session = nil
	if s then
		s.Maid:Destroy()
	end
	if active then
		active = false
		restoreDefaultCamera()
	end
end

local function shakeFootstep(model: Model, landing: boolean)
	local s = session
	if not s or model ~= s.Model then
		return
	end
	if landing then
		CameraController.Shake(Config.Camera.ShakeLanding)
	else
		local fast = model:GetAttribute(Attributes.MoveMode) == "Fast"
		CameraController.Shake(Config.Camera.ShakeFootstep * (if fast then FAST_FOOTSTEP_SHAKE else 1))
	end
end

local function beginSession(model: Model)
	endSession()
	local s: Session = { Model = model, Id = WalkerWatcher.Id(model) or "", Maid = Maid.new(), Root = nil, Eye = nil, NextResolve = 0 }
	session = s
	resolveSession(s)
	QueryFilter.SetExtras(collisionFilter, { model })

	-- Initial view: behind the hull, or the cockpit if the pilot prefers it.
	local settings = controllers.SettingsController
	local preferCockpit = settings ~= nil and settings.Get("PreferCockpitCamera") == true
	mode = if preferCockpit then "Cockpit" else "External"
	externalYaw = 0
	externalPitch = DEFAULT_EXTERNAL_PITCH
	cockpitYaw = 0
	cockpitPitch = 0
	trauma = 0
	local root = s.Root
	if root then
		hullYaw = hullYawOf(root)
		pivot = root.Position + Vector3.new(0, setting("CameraHeight", 7), 0)
	end
	distance = setting("CameraDistance", 30)
	savedFov = camera.FieldOfView
	fov = Config.Camera.BaseFov
	active = true
	beginTransition()
	camera.CameraType = Enum.CameraType.Scriptable
	RunService:BindToRenderStep(RENDER_STEP_NAME, RENDER_PRIORITY, render)

	-- Landing shake from the server state when no animator footstep reports it.
	s.Maid:Add(model:GetAttributeChangedSignal(Attributes.MotionState):Connect(function()
		local animator = controllers.WalkerAnimator
		if (animator == nil or animator.Footstep == nil) and WalkerQuery.Motion(model) == "LANDING" then
			CameraController.Shake(Config.Camera.ShakeLanding)
		end
	end))
end

function CameraController.Init(registry: { [string]: any })
	controllers = registry
end

function CameraController.Start()
	if started then
		return
	end
	started = true
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		local current = Workspace.CurrentCamera
		if current then
			camera = current
			if active then
				camera.CameraType = Enum.CameraType.Scriptable
			end
		end
	end)

	WalkerWatcher.PilotChanged:Connect(function(model: Model?)
		if model then
			beginSession(model)
		else
			endSession()
		end
	end)
	WalkerWatcher.WalkerRemoving:Connect(function(model: Model)
		if session and session.Model == model then
			endSession()
		end
	end)
	local current = WalkerWatcher.Piloted()
	if current then
		beginSession(current)
	end

	-- Right stick look.
	UserInputService.InputChanged:Connect(function(input: InputObject)
		if input.KeyCode == Enum.KeyCode.Thumbstick2 then
			stick = Vector2.new(input.Position.X, input.Position.Y)
		end
	end)
	UserInputService.InputEnded:Connect(function(input: InputObject)
		if input.KeyCode == Enum.KeyCode.Thumbstick2 then
			stick = Vector2.zero
		end
	end)

	-- Camera toggle (Action routing table).
	local input = controllers.InputController
	if input and input.Action then
		input.Action:Connect(function(name: string)
			if name == "Camera" and active then
				CameraController.SetMode(if mode == "External" then "Cockpit" else "External")
			end
		end)
	end

	-- Automatic shakes.
	local animator = controllers.WalkerAnimator
	if animator and animator.Footstep then
		animator.Footstep:Connect(function(model: Model, _side: any, _position: any, _normal: any, _material: any, _water: any, landing: any)
			shakeFootstep(model, landing == true)
		end)
	end
	local weapon = controllers.WeaponController
	if weapon and weapon.Fired then
		weapon.Fired:Connect(function()
			if active then
				CameraController.Shake(Config.Camera.ShakeFire)
			end
		end)
	end
	Net.Fx:Connect(function(kind: string, data: { [string]: any })
		local s = session
		if not s or data.WalkerId ~= s.Id then
			return
		end
		if kind == "Impact" and data.Kind ~= "Shield" then
			CameraController.Shake(Config.Camera.ShakeHit)
		elseif kind == "ShieldHit" then
			local strength = if type(data.Strength) == "number" then math.clamp(data.Strength, 0.2, 1) else 0.6
			CameraController.Shake(Config.Camera.ShakeHit * 0.6 * strength)
		elseif kind == "Destroyed" then
			CameraController.Shake(1)
		end
	end)
end

function CameraController.Mode(): Mode
	return mode
end

function CameraController.SetMode(newMode: Mode)
	setMode(newMode)
end

-- Adds camera shake (0..1 trauma units), scaled by the CameraShake setting.
function CameraController.Shake(amount: number)
	if not active or type(amount) ~= "number" then
		return
	end
	trauma = CameraMath.AddTrauma(trauma, amount, setting("CameraShake", 0.8))
end

-- Aim ray (unit direction) through the screen centre, or through the mouse
-- cursor while the cursor is free. Uses the un-shaken camera frame.
function CameraController.AimRay(): Ray
	local cam = camera
	if active and cursorFree() then
		local mouse = UserInputService:GetMouseLocation()
		local ray = cam:ViewportPointToRay(mouse.X, mouse.Y)
		local direction = ray.Direction.Unit
		if aimFrame and renderedFrame then
			-- Undo the shake rotation so the aim stays steady.
			direction = (aimFrame :: CFrame):VectorToWorldSpace((renderedFrame :: CFrame):VectorToObjectSpace(direction))
			return Ray.new((aimFrame :: CFrame).Position, direction)
		end
		return Ray.new(ray.Origin, direction)
	end
	if active and aimFrame then
		return Ray.new((aimFrame :: CFrame).Position, (aimFrame :: CFrame).LookVector)
	end
	local viewport = cam.ViewportSize
	local ray = cam:ViewportPointToRay(viewport.X / 2, viewport.Y / 2)
	return Ray.new(ray.Origin, ray.Direction.Unit)
end

return CameraController
