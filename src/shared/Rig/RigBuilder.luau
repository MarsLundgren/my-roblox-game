--!strict
-- Builds the walker model from the rig manifest: an invisible physics Root,
-- one Motor6D-driven segment part per moving segment, the visual pieces
-- (imported MeshParts, or proxy blocks when the meshes were not imported),
-- the cockpit console with its four displays, the pilot seat, the muzzle,
-- the shield bubble and the headlights. See docs/ARCHITECTURE.md section 3.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(script.Parent.Parent.Config)
local Attributes = require(script.Parent.Parent.Attributes)
local Manifest = require(script.Parent.RigManifest)

local RigBuilder = {}

export type Rig = {
	Model: Model,
	Root: BasePart,
	Segments: { [string]: BasePart },
	Motors: { [string]: Motor6D },
	RestC0: { [string]: CFrame },
	Pieces: { BasePart },
	Seat: Seat,
	EyePoint: Attachment,
	Muzzle: Attachment,
	Displays: { [string]: BasePart },
	ShieldBubble: BasePart,
	Headlights: { SpotLight },
	UsingProxy: boolean,
	Scale: number,
}

export type BuildOptions = {
	Name: string?,
	Scale: number?,
	Preview: boolean?,
}

-- Display surfaces face the pilot: the console looks forward (-Z), so the
-- pilot sees each display part's Back face.
RigBuilder.DisplayFace = Enum.NormalId.Back
RigBuilder.DisplayNames = { "Targeting", "Systems", "Damage", "Navigation" }

-- Cockpit layout in model space (studs, before scale), relative to the seat surface.
-- Original console design: a low, angled dashboard ahead of the pilot's knees.
local SEAT = Manifest.Anchors.SeatSurface
local CONSOLE_CENTER = SEAT + Vector3.new(0, 1.25, -1.35)
local CONSOLE_TILT = math.rad(38) -- surface tipped back towards the pilot
local CONSOLE_SIZE = Vector3.new(2.5, 0.16, 1.15)
local EYE_OFFSET = Vector3.new(0, 2.75, -0.15)
local SHIELD_CENTER = Vector3.new(0, 9.2, 0.2)
local SHIELD_DIAMETER = 21
local HEADLIGHTS = {
	{ Name = "HeadlightLeft", Position = Vector3.new(-0.75, 12.1, -4.55) },
	{ Name = "HeadlightRight", Position = Vector3.new(0.75, 12.1, -4.55) },
}

local SEGMENT_SIZE = Vector3.new(0.2, 0.2, 0.2)
local warned: { [string]: boolean } = {}

local function warnOnce(key: string, message: string)
	if warned[key] then
		return
	end
	warned[key] = true
	warn("[Walker] " .. message)
end

function RigBuilder.MeshSource(): Model?
	local assets = ReplicatedStorage:FindFirstChild("WalkerAssets")
	if not assets then
		return nil
	end
	local source = assets:FindFirstChild(Config.Rig.MeshModelName)
	if source and source:IsA("Model") then
		return source
	end
	return nil
end

local function findMesh(source: Model, name: string): MeshPart?
	local found = source:FindFirstChild(name, true)
	if found and found:IsA("MeshPart") then
		return found
	end
	return nil
end

local function absVector(v: Vector3): Vector3
	return Vector3.new(math.abs(v.X), math.abs(v.Y), math.abs(v.Z))
end

-- Compares proportions of the imported mesh to the expected (rotation-adjusted)
-- size so a mis-rotated import is reported instead of silently squashed.
local function proportionsMatch(meshSize: Vector3, expected: Vector3): boolean
	local tolerance = Config.Rig.SizeTolerance
	local a = meshSize / math.max(meshSize.Magnitude, 1e-6)
	local b = expected / math.max(expected.Magnitude, 1e-6)
	local d = (a - b)
	return math.abs(d.X) <= tolerance and math.abs(d.Y) <= tolerance and math.abs(d.Z) <= tolerance
end

local function configurePiece(part: BasePart, anchored: boolean)
	part.Anchored = anchored
	part.Massless = true
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = true
	part.CastShadow = true
end

local function weld(part0: BasePart, part1: BasePart, parent: Instance?)
	local w = Instance.new("Weld")
	w.Name = "PieceWeld"
	w.Part0 = part0
	w.Part1 = part1
	w.C0 = part0.CFrame:ToObjectSpace(part1.CFrame)
	w.C1 = CFrame.identity
	w.Parent = parent or part1
	return w
end

local function newPart(name: string, size: Vector3, cframe: CFrame, parent: Instance): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cframe
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function tag(part: BasePart, component: string, segment: string, paint: string)
	part:SetAttribute(Attributes.PartComponent, component)
	part:SetAttribute(Attributes.PartSegment, segment)
	part:SetAttribute(Attributes.PartPaint, paint)
end

local function buildPieces(
	model: Model,
	origin: CFrame,
	scale: number,
	segments: { [string]: BasePart },
	anchored: boolean
): ({ BasePart }, boolean)
	local folder = Instance.new("Folder")
	folder.Name = "Pieces"
	folder.Parent = model

	local source = RigBuilder.MeshSource()
	local usingProxy = source == nil
	local rotation = Config.Rig.ImportRotation
	local pieces: { BasePart } = {}

	for _, piece in Manifest.Pieces do
		local segInfo = Manifest.Segments[piece.Segment]
		local segPart = segments[piece.Segment]
		local cframe = origin * CFrame.new(piece.Center * scale) * rotation
		local localSize = absVector(rotation:VectorToObjectSpace(piece.Size * scale))
		local part: BasePart
		local mesh = if source then findMesh(source, piece.Name) else nil
		if mesh then
			local clone = mesh:Clone()
			for _, child in clone:GetChildren() do
				-- keep surface appearances / textures; drop scripts, welds and constraints from the import
				if not (child:IsA("SurfaceAppearance") or child:IsA("Texture") or child:IsA("Decal")) then
					child:Destroy()
				end
			end
			if not proportionsMatch(mesh.MeshSize, localSize) then
				warnOnce(
					"size_" .. piece.Name,
					string.format(
						"WalkerMeshes piece %s size %s does not match the manifest %s; check Config.Rig.ImportRotation (docs/INSTALL.md, Orientation check).",
						piece.Name,
						tostring(mesh.MeshSize),
						tostring(localSize)
					)
				)
			end
			clone.Size = localSize
			part = clone
		else
			if source then
				usingProxy = true
				warnOnce("missing_" .. piece.Name, "WalkerMeshes has no MeshPart named " .. piece.Name .. "; using a proxy block for it.")
			end
			local proxy = Instance.new("Part")
			proxy.Size = localSize
			proxy.Material = Enum.Material.Metal
			proxy.TopSurface = Enum.SurfaceType.Smooth
			proxy.BottomSurface = Enum.SurfaceType.Smooth
			part = proxy
		end
		part.Name = piece.Name
		part.CFrame = cframe
		configurePiece(part, anchored)
		tag(part, segInfo.Component, piece.Segment, segInfo.Paint)
		part.Parent = folder
		weld(segPart, part)
		table.insert(pieces, part)
	end
	return pieces, usingProxy
end

local function buildCockpit(model: Model, origin: CFrame, scale: number, segments: { [string]: BasePart }, anchored: boolean, preview: boolean)
	local folder = Instance.new("Folder")
	folder.Name = "Cockpit"
	folder.Parent = model
	local hull = segments.Hull
	local seatSeg = segments.Seat

	local consoleModel = Instance.new("Model")
	consoleModel.Name = "Console"
	consoleModel.Parent = folder

	local consoleCF = origin * CFrame.new(CONSOLE_CENTER * scale) * CFrame.Angles(CONSOLE_TILT, 0, 0)
	local plate = newPart("ConsolePlate", CONSOLE_SIZE * scale, consoleCF, consoleModel)
	plate.Material = Enum.Material.Metal
	configurePiece(plate, anchored)
	tag(plate, "Cockpit", "Hull", "Secondary")
	weld(hull, plate)

	-- Support strut from the plate down into the hull.
	local strutCF = consoleCF * CFrame.new(0, -0.45 * scale, 0.25 * scale)
	local strut = newPart("ConsoleStrut", Vector3.new(0.3, 0.8, 0.3) * scale, strutCF, consoleModel)
	strut.Material = Enum.Material.DiamondPlate
	configurePiece(strut, anchored)
	tag(strut, "Cockpit", "Hull", "Accent")
	weld(hull, strut)

	-- Four displays laid out 2 x 2 on the plate, slightly raised.
	local displays: { [string]: BasePart } = {}
	local w = (CONSOLE_SIZE.X - 0.2) / 2
	local d = (CONSOLE_SIZE.Z - 0.15) / 2
	local layout: { [string]: Vector3 } = {
		Targeting = Vector3.new(-w / 2 - 0.03, 0, -d / 2 - 0.02),
		Systems = Vector3.new(w / 2 + 0.03, 0, -d / 2 - 0.02),
		Damage = Vector3.new(-w / 2 - 0.03, 0, d / 2 + 0.02),
		Navigation = Vector3.new(w / 2 + 0.03, 0, d / 2 + 0.02),
	}
	for _, name in RigBuilder.DisplayNames do
		-- The display part is rotated so its Back face (DisplayFace) looks up/back at the pilot.
		local offset = layout[name] * scale + Vector3.new(0, (CONSOLE_SIZE.Y / 2 + 0.03) * scale, 0)
		local cf = consoleCF * CFrame.new(offset) * CFrame.Angles(math.rad(-90), 0, 0)
		local display = newPart("Display" .. name, Vector3.new(w, d, 0.06) * scale, cf, consoleModel)
		display.Material = Enum.Material.Glass
		display.Color = Color3.fromRGB(10, 14, 16)
		display.Transparency = 0
		configurePiece(display, anchored)
		tag(display, "Cockpit", "Hull", "Screen")
		weld(hull, display)
		displays[name] = display
	end

	-- Pilot seat (a real Seat so the character sits; CanTouch false so it never auto-seats).
	local seatCF = origin * CFrame.new((SEAT + Config.Rig.SeatOffset) * scale)
	local seat = Instance.new("Seat")
	seat.Name = "PilotSeat"
	seat.Size = Config.Rig.SeatSize * scale
	seat.CFrame = seatCF
	seat.Transparency = 1
	seat.Anchored = anchored
	seat.Massless = true
	seat.CanCollide = false
	seat.CanTouch = false
	seat.CanQuery = false
	seat.Disabled = preview
	seat.Parent = folder
	weld(seatSeg, seat)

	local eye = Instance.new("Attachment")
	eye.Name = "EyePoint"
	eye.Position = (SEAT + EYE_OFFSET - Manifest.Segments.Hull.Pivot) * scale
	eye.Parent = hull

	return displays, seat, eye
end

local function buildShield(model: Model, origin: CFrame, scale: number, root: BasePart, anchored: boolean): BasePart
	local bubble = Instance.new("Part")
	bubble.Name = "ShieldBubble"
	bubble.Shape = Enum.PartType.Ball
	bubble.Size = Vector3.one * SHIELD_DIAMETER * scale
	bubble.CFrame = origin * CFrame.new(SHIELD_CENTER * scale)
	bubble.Material = Enum.Material.ForceField
	bubble.Color = Color3.fromRGB(110, 190, 255)
	bubble.Transparency = 1
	bubble.Anchored = anchored
	bubble.Massless = true
	bubble.CanCollide = false
	bubble.CanTouch = false
	bubble.CanQuery = false
	bubble.CastShadow = false
	bubble.Parent = model
	weld(root, bubble)
	return bubble
end

local function buildLights(model: Model, origin: CFrame, scale: number, hull: BasePart, anchored: boolean): { SpotLight }
	local folder = Instance.new("Folder")
	folder.Name = "Lights"
	folder.Parent = model
	local lights: { SpotLight } = {}
	for _, info in HEADLIGHTS do
		local lens = newPart(info.Name, Vector3.new(0.45, 0.3, 0.12) * scale, origin * CFrame.new(info.Position * scale), folder)
		lens.Material = Enum.Material.Neon
		lens.Color = Color3.fromRGB(255, 236, 200)
		configurePiece(lens, anchored)
		lens.CanQuery = false
		tag(lens, "Body", "Hull", "Light")
		weld(hull, lens)
		local light = Instance.new("SpotLight")
		light.Name = "Headlight"
		light.Face = Enum.NormalId.Front
		light.Angle = 55
		light.Range = 55
		light.Brightness = 2.2
		light.Shadows = true
		light.Enabled = false
		light.Parent = lens
		table.insert(lights, light)
	end
	return lights
end

-- Builds a complete walker at the origin (callers pivot it into place).
function RigBuilder.Build(options: BuildOptions?): Rig
	local opts: BuildOptions = options or {}
	local scale = (opts.Scale or 1) * Config.Rig.Scale
	local preview = opts.Preview == true
	local anchored = preview

	local model = Instance.new("Model")
	model.Name = opts.Name or "Walker"
	model.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	model:SetAttribute("RigScale", scale)
	local origin = CFrame.identity

	local root = newPart("Root", Config.Rig.RootSize * scale, origin * CFrame.new(Config.Rig.RootOffset * scale), model)
	root.Transparency = 1
	root.CanCollide = not preview
	root.CanTouch = true
	root.CanQuery = false
	root.Anchored = true
	root.CustomPhysicalProperties = PhysicalProperties.new(Config.Rig.RootDensity, 0.6, 0, 1, 1)
	model.PrimaryPart = root

	local rootAttachment = Instance.new("Attachment")
	rootAttachment.Name = "RootAttachment"
	rootAttachment.Parent = root

	if not preview then
		local drive = Instance.new("LinearVelocity")
		drive.Name = "Drive"
		drive.Attachment0 = rootAttachment
		drive.RelativeTo = Enum.ActuatorRelativeTo.World
		drive.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
		drive.ForceLimitsEnabled = true
		drive.ForceLimitMode = Enum.ForceLimitMode.PerAxis
		drive.MaxAxesForce = Vector3.zero
		drive.VectorVelocity = Vector3.zero
		drive.Parent = root

		local upright = Instance.new("AlignOrientation")
		upright.Name = "Upright"
		upright.Mode = Enum.OrientationAlignmentMode.OneAttachment
		upright.Attachment0 = rootAttachment
		upright.RigidityEnabled = false
		upright.MaxTorque = math.huge
		upright.Responsiveness = 30
		upright.CFrame = CFrame.identity
		upright.Parent = root
	end

	-- Segment parts and motors.
	local segFolder = Instance.new("Folder")
	segFolder.Name = "Segments"
	segFolder.Parent = model
	local segments: { [string]: BasePart } = {}
	local motors: { [string]: Motor6D } = {}
	local restC0: { [string]: CFrame } = {}
	for _, name in Manifest.SegmentOrder do
		local info = Manifest.Segments[name]
		local part = newPart(name, SEGMENT_SIZE, origin * CFrame.new(info.Pivot * scale), segFolder)
		part.Transparency = 1
		part.Anchored = anchored
		part.Massless = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		segments[name] = part
		local parentPart = if info.Parent then segments[info.Parent] else root
		local motor = Instance.new("Motor6D")
		motor.Name = "Joint"
		motor.Part0 = parentPart
		motor.Part1 = part
		motor.C0 = parentPart.CFrame:ToObjectSpace(part.CFrame)
		motor.C1 = CFrame.identity
		motor.Parent = part
		motors[name] = motor
		restC0[name] = motor.C0
	end

	local pieces, usingProxy = buildPieces(model, origin, scale, segments, anchored)
	local displays, seat, eye = buildCockpit(model, origin, scale, segments, anchored, preview)

	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = (Manifest.Anchors.Muzzle - Manifest.Segments.Gun.Pivot) * scale
	muzzle.Parent = segments.Gun

	local bubble = buildShield(model, origin, scale, root, anchored)
	local headlights = buildLights(model, origin, scale, segments.Hull, anchored)

	local cosmetics = Instance.new("Folder")
	cosmetics.Name = "Cosmetics"
	cosmetics.Parent = model
	local fx = Instance.new("Folder")
	fx.Name = "FX"
	fx.Parent = model

	model:SetAttribute(Attributes.UsingProxyMeshes, usingProxy)
	if usingProxy and not preview then
		warnOnce(
			"proxy",
			"WalkerMeshes not found in ReplicatedStorage.WalkerAssets: using proxy meshes. Import assets/models/WalkerRig.fbx (docs/INSTALL.md, step 2)."
		)
	end

	return {
		Model = model,
		Root = root,
		Segments = segments,
		Motors = motors,
		RestC0 = restC0,
		Pieces = pieces,
		Seat = seat,
		EyePoint = eye,
		Muzzle = muzzle,
		Displays = displays,
		ShieldBubble = bubble,
		Headlights = headlights,
		UsingProxy = usingProxy,
		Scale = scale,
	}
end

-- Re-discovers the Rig table from an existing walker model (e.g. on clients).
-- Returns nil while the model is incomplete (not streamed in yet).
function RigBuilder.FromModel(model: Model): Rig?
	local root = model.PrimaryPart or model:FindFirstChild("Root")
	local segFolder = model:FindFirstChild("Segments")
	local piecesFolder = model:FindFirstChild("Pieces")
	local cockpit = model:FindFirstChild("Cockpit")
	if not (root and root:IsA("BasePart") and segFolder and piecesFolder and cockpit) then
		return nil
	end
	local segments: { [string]: BasePart } = {}
	local motors: { [string]: Motor6D } = {}
	local restC0: { [string]: CFrame } = {}
	for _, name in Manifest.SegmentOrder do
		local part = segFolder:FindFirstChild(name)
		if not (part and part:IsA("BasePart")) then
			return nil
		end
		local motor = part:FindFirstChild("Joint")
		if not (motor and motor:IsA("Motor6D")) then
			return nil
		end
		segments[name] = part
		motors[name] = motor
		restC0[name] = motor.C0
	end
	local pieces: { BasePart } = {}
	for _, child in piecesFolder:GetChildren() do
		if child:IsA("BasePart") then
			table.insert(pieces, child)
		end
	end
	local seat = cockpit:FindFirstChild("PilotSeat")
	local console = cockpit:FindFirstChild("Console")
	local eye = segments.Hull:FindFirstChild("EyePoint")
	local muzzle = segments.Gun:FindFirstChild("Muzzle")
	local bubble = model:FindFirstChild("ShieldBubble")
	if
		not (seat and seat:IsA("Seat"))
		or not console
		or not (eye and eye:IsA("Attachment"))
		or not (muzzle and muzzle:IsA("Attachment"))
		or not (bubble and bubble:IsA("BasePart"))
	then
		return nil
	end
	local displays: { [string]: BasePart } = {}
	for _, name in RigBuilder.DisplayNames do
		local display = console:FindFirstChild("Display" .. name)
		if display and display:IsA("BasePart") then
			displays[name] = display
		end
	end
	local headlights: { SpotLight } = {}
	local lights = model:FindFirstChild("Lights")
	if lights then
		for _, d in lights:GetDescendants() do
			if d:IsA("SpotLight") then
				table.insert(headlights, d)
			end
		end
	end
	local scale = model:GetAttribute("RigScale")
	return {
		Model = model,
		Root = root,
		Segments = segments,
		Motors = motors,
		RestC0 = restC0,
		Pieces = pieces,
		Seat = seat,
		EyePoint = eye,
		Muzzle = muzzle,
		Displays = displays,
		ShieldBubble = bubble,
		Headlights = headlights,
		UsingProxy = model:GetAttribute(Attributes.UsingProxyMeshes) == true,
		Scale = if type(scale) == "number" then scale else Config.Rig.Scale,
	}
end

return RigBuilder
