--!strict
-- Applies a validated customization selection to a built rig: recolours every
-- part by its Paint attribute, tints the lights, rebuilds the hull markings and
-- the optional attachments (original simple-part designs). Idempotent: calling
-- it again replaces the previous markings and attachments.

local Config = require(script.Parent.Parent.Config)
local Attributes = require(script.Parent.Parent.Attributes)
local Customization = require(script.Parent.Parent.Sim.Customization)
local Manifest = require(script.Parent.RigManifest)
local RigBuilder = require(script.Parent.RigBuilder)

local Cosmetics = {}

export type Info = { UnitNumber: string, Tally: number }

local HULL_PIVOT = Manifest.Segments.Hull.Pivot
local MAX_TALLY_MARKS = 20

local function segmentLocal(segment: string, modelPosition: Vector3, scale: number): CFrame
	return CFrame.new((modelPosition - Manifest.Segments[segment].Pivot) * scale)
end

local function addPart(
	rig: RigBuilder.Rig,
	parent: Instance,
	segment: string,
	name: string,
	size: Vector3,
	localCF: CFrame,
	paint: string,
	shape: Enum.PartType?
): Part
	local seg = rig.Segments[segment]
	local p = Instance.new("Part")
	p.Name = name
	if shape then
		p.Shape = shape
	end
	p.Size = size * rig.Scale
	p.CFrame = seg.CFrame * localCF
	p.Material = if paint == "Light" then Enum.Material.Neon else Enum.Material.Metal
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Anchored = seg.Anchored
	p.Massless = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = true
	p:SetAttribute(Attributes.PartComponent, Manifest.Segments[segment].Component)
	p:SetAttribute(Attributes.PartSegment, segment)
	p:SetAttribute(Attributes.PartPaint, paint)
	p.Parent = parent
	local w = Instance.new("Weld")
	w.Name = "PieceWeld"
	w.Part0 = seg
	w.Part1 = p
	w.C0 = localCF
	w.Parent = p
	return p
end

local function paintPart(part: BasePart, colors: { [string]: Color3 })
	local paint = part:GetAttribute(Attributes.PartPaint)
	if type(paint) ~= "string" then
		return
	end
	local color = colors[paint]
	if color then
		part.Color = color
	end
end

-- Markings -------------------------------------------------------------------

local function markingPanel(rig: RigBuilder.Rig, parent: Instance, side: number): (Part, SurfaceGui)
	-- Thin invisible carrier just outside the hull side, gui facing outwards.
	local hullCenter = Manifest.Segments.Hull.BoundsCenter
	local hullSize = Manifest.Segments.Hull.BoundsSize
	local position = Vector3.new(side * (hullSize.X / 2 + 0.03), hullCenter.Y - 0.2, hullCenter.Z - 1.2)
	local carrier = addPart(rig, parent, "Hull", if side < 0 then "MarkingLeft" else "MarkingRight", Vector3.new(0.05, 1.6, 3.2), segmentLocal("Hull", position, rig.Scale), "None")
	carrier.Transparency = 1
	carrier.CanQuery = false
	local gui = Instance.new("SurfaceGui")
	gui.Name = "Marking"
	gui.Face = if side < 0 then Enum.NormalId.Left else Enum.NormalId.Right
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 60
	gui.LightInfluence = 1
	gui.Parent = carrier
	return carrier, gui
end

local function frame(parent: Instance, position: UDim2, size: UDim2, color: Color3, rotation: number?): Frame
	local f = Instance.new("Frame")
	f.BorderSizePixel = 0
	f.BackgroundColor3 = color
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Position = position
	f.Size = size
	f.Rotation = rotation or 0
	f.Parent = parent
	return f
end

local function drawMarking(gui: SurfaceGui, marking: string, colors: { [string]: Color3 }, info: Info)
	local color = colors.Accent
	if marking == "UnitNumber" then
		local label = Instance.new("TextLabel")
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 0.8)
		label.Position = UDim2.fromScale(0, 0.1)
		label.Font = Enum.Font.Michroma
		label.TextScaled = true
		label.TextColor3 = color
		label.Text = info.UnitNumber
		label.Parent = gui
	elseif marking == "HazardStripes" then
		local clip = Instance.new("Frame")
		clip.BackgroundTransparency = 1
		clip.ClipsDescendants = true
		clip.Size = UDim2.fromScale(1, 0.35)
		clip.Position = UDim2.fromScale(0, 0.6)
		clip.Parent = gui
		for i = 0, 9 do
			frame(clip, UDim2.fromScale(i / 9, 0.5), UDim2.new(0, 22, 2.2, 0), color, 35)
		end
	elseif marking == "Chevrons" then
		for i = 0, 2 do
			local x = 0.3 + i * 0.2
			frame(gui, UDim2.fromScale(x, 0.38), UDim2.new(0, 70, 0, 16), color, 40)
			frame(gui, UDim2.fromScale(x, 0.62), UDim2.new(0, 70, 0, 16), color, -40)
		end
	elseif marking == "ServiceTally" then
		local count = math.clamp(math.floor(info.Tally), 0, MAX_TALLY_MARKS)
		local groups = math.ceil(count / 5)
		for g = 0, groups - 1 do
			local inGroup = math.min(5, count - g * 5)
			local gx = 0.1 + (g % 4) * 0.22
			local gy = if g < 4 then 0.32 else 0.7
			for m = 0, math.min(inGroup, 4) - 1 do
				frame(gui, UDim2.fromScale(gx + m * 0.035, gy), UDim2.new(0, 8, 0.28, 0), color)
			end
			if inGroup == 5 then
				frame(gui, UDim2.fromScale(gx + 0.05, gy), UDim2.new(0.17, 0, 0, 8), color, -25)
			end
		end
	end
end

-- Attachments ----------------------------------------------------------------

local function buildAttachment(rig: RigBuilder.Rig, parent: Instance, name: string, colors: { [string]: Color3 })
	local s = rig.Scale
	local folder = Instance.new("Model")
	folder.Name = name
	folder.Parent = parent
	local hullTop = Manifest.Segments.Hull.BoundsCenter.Y + Manifest.Segments.Hull.BoundsSize.Y / 2
	local hullRear = Manifest.Segments.Hull.BoundsCenter.Z + Manifest.Segments.Hull.BoundsSize.Z / 2
	local hullHalfX = Manifest.Segments.Hull.BoundsSize.X / 2
	if name == "SensorMast" then
		local base = Vector3.new(0.9, hullTop - 0.4, 0.4)
		addPart(rig, folder, "Hull", "MastPole", Vector3.new(1.8, 0.18, 0.18), segmentLocal("Hull", base + Vector3.new(0, 0.9, 0), s) * CFrame.Angles(0, 0, math.rad(90)), "Secondary", Enum.PartType.Cylinder)
		addPart(rig, folder, "Hull", "MastHead", Vector3.new(0.7, 0.35, 0.45), segmentLocal("Hull", base + Vector3.new(0, 1.9, 0), s), "Accent")
		addPart(rig, folder, "Hull", "MastLens", Vector3.new(0.5, 0.16, 0.05), segmentLocal("Hull", base + Vector3.new(0, 1.9, -0.25), s), "Light")
	elseif name == "SideLamps" then
		for _, side in { -1, 1 } do
			local pos = Vector3.new(side * (hullHalfX + 0.12), 12.0, -3.4)
			addPart(rig, folder, "Hull", "LampHousing", Vector3.new(0.3, 0.4, 0.6), segmentLocal("Hull", pos, s), "Secondary")
			local lens = addPart(rig, folder, "Hull", "LampLens", Vector3.new(0.22, 0.3, 0.05), segmentLocal("Hull", pos + Vector3.new(0, 0, -0.32), s), "Light")
			local light = Instance.new("PointLight")
			light.Range = 10
			light.Brightness = 1.2
			light.Color = colors.Light
			light.Parent = lens
		end
	elseif name == "ArmorSkirts" then
		for _, side in { -1, 1 } do
			local segment = if side < 0 then "LeftThigh" else "RightThigh"
			local info = Manifest.Segments[segment]
			local pos = info.BoundsCenter + Vector3.new(side * (info.BoundsSize.X / 2 + 0.1), 0, 0)
			addPart(rig, folder, segment, "SkirtPlate", Vector3.new(0.12, 1.6, 3.4), segmentLocal(segment, pos, s), "Primary")
		end
	elseif name == "AntennaExtension" then
		local base = Vector3.new(-0.9, hullTop - 0.3, hullRear - 0.6)
		addPart(rig, folder, "Hull", "AntennaBase", Vector3.new(0.3, 0.3, 0.3), segmentLocal("Hull", base, s), "Secondary")
		addPart(rig, folder, "Hull", "AntennaRod", Vector3.new(3.2, 0.07, 0.07), segmentLocal("Hull", base + Vector3.new(0, 1.6, 0), s) * CFrame.Angles(0, 0, math.rad(90)), "Accent", Enum.PartType.Cylinder)
	elseif name == "PowerCells" then
		for _, side in { -1, 1 } do
			local pos = Vector3.new(side * 0.55, hullTop - 1.2, hullRear + 0.25)
			addPart(rig, folder, "Hull", "Cell", Vector3.new(1.3, 0.5, 0.5), segmentLocal("Hull", pos, s) * CFrame.Angles(0, 0, math.rad(90)), "Secondary", Enum.PartType.Cylinder)
			addPart(rig, folder, "Hull", "CellBand", Vector3.new(0.12, 0.55, 0.55), segmentLocal("Hull", pos + Vector3.new(0, 0.3, 0), s) * CFrame.Angles(0, 0, math.rad(90)), "Light", Enum.PartType.Cylinder)
		end
	end
end

function Cosmetics.Apply(rig: RigBuilder.Rig, selection: Customization.Selection, info: Info)
	local base = Customization.Colors(selection)
	local colors: { [string]: Color3 } = {
		Primary = base.Primary,
		Secondary = base.Secondary,
		Accent = base.Accent,
		Light = base.Light,
	}

	for _, part in rig.Pieces do
		-- Imported meshes with their own SurfaceAppearance keep their texture colours.
		if not part:FindFirstChildOfClass("SurfaceAppearance") then
			paintPart(part, colors)
		end
	end
	for _, d in rig.Model:GetDescendants() do
		if d:IsA("BasePart") and d.Parent and d.Parent.Name ~= "Pieces" and d.Parent.Name ~= "Cosmetics" then
			paintPart(d, colors)
		end
	end
	for _, light in rig.Headlights do
		light.Color = colors.Light
	end

	local folder = rig.Model:FindFirstChild("Cosmetics")
	if not folder then
		local f = Instance.new("Folder")
		f.Name = "Cosmetics"
		f.Parent = rig.Model
		folder = f
	end
	local cosmetics = folder :: Instance
	cosmetics:ClearAllChildren()

	if selection.Marking ~= "None" then
		for _, side in { -1, 1 } do
			local _, gui = markingPanel(rig, cosmetics, side)
			drawMarking(gui, selection.Marking, colors, info)
		end
	end

	local allowed: { [string]: boolean } = {}
	for _, name in Config.Customization.Attachments do
		allowed[name] = true
	end
	for _, name in selection.Attachments do
		if allowed[name] then
			buildAttachment(rig, cosmetics, name, colors)
		end
	end
	for _, d in cosmetics:GetDescendants() do
		if d:IsA("BasePart") then
			paintPart(d, colors)
		end
	end
	local _ = HULL_PIVOT
end

return Cosmetics
