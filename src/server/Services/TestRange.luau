--!strict
-- Builds the demonstration range ("WALKER PROVING GROUND") from the pure
-- description in Range/RangeLayout when Config.TestRange.Enabled is true:
-- ground, deployment pads, spawn, maintenance bay, sand / mud / rock / water
-- surfaces, a climbable and an unclimbable slope, steps and a barrier wall,
-- training drones, a backstop, loose props and signs. Built once per server.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Attributes = require(Shared.Attributes)

local RangeLayout = require(script.Parent.Range.RangeLayout)

local TestRange = {}

local services: { [string]: any } = {}
local pads: { BasePart } = {}
local bays: { BasePart } = {}
local PROP_TAG = Config.Effects.ReactivePropTag
TestRange.PropTag = PROP_TAG

local function part(name: string, size: Vector3, cframe: CFrame, parent: Instance, material: Enum.Material, color: Color3): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Material = material
	p.Color = color
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function sign(parent: Instance, text: string, position: Vector3, facing: Vector3)
	local board = part("Sign", Vector3.new(24, 5, 0.6), CFrame.lookAt(position + Vector3.new(0, 6, 0), position + Vector3.new(0, 6, 0) + facing), parent, Enum.Material.Metal, Color3.fromRGB(42, 46, 50))
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 30
	gui.Parent = board
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.Michroma
	label.TextScaled = true
	label.TextColor3 = Color3.fromRGB(235, 200, 90)
	label.Text = text
	label.Parent = gui
	for _, x in { -9, 9 } do
		part("SignPost", Vector3.new(0.6, 6, 0.6), board.CFrame * CFrame.new(x, -5.5, 0.6), parent, Enum.Material.Metal, Color3.fromRGB(60, 62, 66))
	end
end

local function buildGround(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	local center = origin * CFrame.new(layout.GroundCenter + Vector3.new(0, -layout.GroundDepth / 2, 0))
	local size = Vector3.new(layout.GroundSize, layout.GroundDepth, layout.GroundSize)
	local terrain = Workspace.Terrain
	if Config.TestRange.BuildTerrain then
		terrain:FillBlock(center, size, Enum.Material.Grass)
		local function patch(box: RangeLayout.Box, material: Enum.Material)
			terrain:FillBlock(origin * CFrame.new(box.Offset + Vector3.new(0, -2, 0)), Vector3.new(box.Size.X, 4, box.Size.Z), material)
		end
		patch(layout.Sand, Enum.Material.Sand)
		patch(layout.Mud, Enum.Material.Mud)
		-- Water basin: carve, then fill with water up to just below the rim top.
		local water = layout.Water
		local depth = water.Size.Y + 2
		terrain:FillBlock(origin * CFrame.new(water.Offset + Vector3.new(0, -depth / 2, 0)), Vector3.new(water.Size.X, depth, water.Size.Z), Enum.Material.Air)
		terrain:FillBlock(origin * CFrame.new(water.Offset + Vector3.new(0, -depth / 2 + 0.5, 0)), Vector3.new(water.Size.X, depth - 1, water.Size.Z), Enum.Material.Water)
	else
		part("Ground", size, center, folder, Enum.Material.Grass, Color3.fromRGB(86, 116, 62))
		local function patch(box: RangeLayout.Box, material: Enum.Material, color: Color3)
			part(box.Name, Vector3.new(box.Size.X, 0.2, box.Size.Z), origin * CFrame.new(box.Offset + Vector3.new(0, 0.1, 0)), folder, material, color)
		end
		patch(layout.Sand, Enum.Material.Sand, Color3.fromRGB(205, 186, 140))
		patch(layout.Mud, Enum.Material.Mud, Color3.fromRGB(92, 72, 52))
	end
	-- Water rim (climbable low wall around the basin).
	local water = layout.Water
	local rim = layout.WaterRim
	local t = layout.WaterRimThickness
	local sx, sz = water.Size.X, water.Size.Z
	local rimColor = Color3.fromRGB(120, 120, 116)
	for _, spec in {
		{ Vector3.new(0, 0, -(sz + t) / 2), Vector3.new(sx + 2 * t, rim, t) },
		{ Vector3.new(0, 0, (sz + t) / 2), Vector3.new(sx + 2 * t, rim, t) },
		{ Vector3.new(-(sx + t) / 2, 0, 0), Vector3.new(t, rim, sz) },
		{ Vector3.new((sx + t) / 2, 0, 0), Vector3.new(t, rim, sz) },
	} do
		part("WaterRim", spec[2], origin * CFrame.new(water.Offset + spec[1] + Vector3.new(0, rim / 2, 0)), folder, Enum.Material.Concrete, rimColor)
	end
end

local function buildRocks(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	local rng = Random.new(7331)
	local area = layout.Rocks
	for i = 1, layout.RockCount do
		local x = (rng:NextNumber() - 0.5) * area.Size.X
		local z = (rng:NextNumber() - 0.5) * area.Size.Z
		local size = Vector3.new(rng:NextNumber(2, 5.5), rng:NextNumber(1, 3.2), rng:NextNumber(2, 5.5))
		local cf = origin * CFrame.new(area.Offset + Vector3.new(x, size.Y * 0.35, z)) * CFrame.Angles(rng:NextNumber(-0.3, 0.3), rng:NextNumber(0, math.pi * 2), rng:NextNumber(-0.3, 0.3))
		part("Rock" .. i, size, cf, folder, Enum.Material.Slate, Color3.fromRGB(104, 100, 96))
	end
end

local function buildRamps(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	for _, ramp in layout.Ramps do
		local thickness = 2
		local plank = part(ramp.Name, Vector3.new(ramp.Width, thickness, ramp.Length), origin * RangeLayout.RampPlankCFrame(ramp.Offset, ramp.Angle, ramp.Length, thickness), folder, Enum.Material.Concrete, if ramp.Climbable then Color3.fromRGB(150, 150, 146) else Color3.fromRGB(150, 96, 80))
		plank:SetAttribute("Climbable", ramp.Climbable)
		local platformCenter = ramp.Offset + Vector3.new(0, ramp.Platform.Y / 2, -(ramp.Run + ramp.Platform.Z / 2))
		part(ramp.Name .. "Platform", ramp.Platform, origin * CFrame.new(platformCenter), folder, Enum.Material.Concrete, Color3.fromRGB(140, 140, 136))
		sign(folder, string.format("%d° SLOPE%s", ramp.Angle, if ramp.Climbable then "" else " - TOO STEEP"), origin.Position + ramp.Offset + Vector3.new(ramp.Width / 2 + 6, 0, 6), Vector3.new(0, 0, 1))
	end
	for _, ledge in layout.Ledges do
		local p = part(ledge.Name, ledge.Size, origin * CFrame.new(ledge.Offset + Vector3.new(0, ledge.Size.Y / 2, 0)), folder, Enum.Material.Concrete, if ledge.Climbable then Color3.fromRGB(160, 158, 150) else Color3.fromRGB(150, 96, 80))
		p:SetAttribute("Climbable", ledge.Climbable)
	end
end

local function buildPads(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	for _, info in layout.Pads do
		local pad = part(info.Id, layout.PadSize, origin * CFrame.new(info.Offset + Vector3.new(0, layout.PadSize.Y / 2, 0)), folder, Enum.Material.DiamondPlate, Color3.fromRGB(70, 74, 78))
		pad:SetAttribute("PadId", info.Id)
		pad:SetAttribute("PadName", info.Name)
		pad:AddTag(Config.Deployment.PadTag)
		-- Painted border (original simple markings).
		for _, spec in {
			{ Vector3.new(0, 0, -layout.PadSize.Z / 2 + 0.4), Vector3.new(layout.PadSize.X, 0.05, 0.8) },
			{ Vector3.new(0, 0, layout.PadSize.Z / 2 - 0.4), Vector3.new(layout.PadSize.X, 0.05, 0.8) },
			{ Vector3.new(-layout.PadSize.X / 2 + 0.4, 0, 0), Vector3.new(0.8, 0.05, layout.PadSize.Z) },
			{ Vector3.new(layout.PadSize.X / 2 - 0.4, 0, 0), Vector3.new(0.8, 0.05, layout.PadSize.Z) },
		} do
			local stripe = part("PadStripe", spec[2], pad.CFrame * CFrame.new(spec[1] + Vector3.new(0, layout.PadSize.Y / 2 + 0.025, 0)), pad, Enum.Material.SmoothPlastic, Color3.fromRGB(235, 190, 60))
			stripe.CanCollide = false
			stripe.CanQuery = false
		end
		local gui = Instance.new("SurfaceGui")
		gui.Face = Enum.NormalId.Top
		gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		gui.PixelsPerStud = 20
		gui.Parent = pad
		local label = Instance.new("TextLabel")
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 0.25)
		label.Position = UDim2.fromScale(0, 0.72)
		label.Font = Enum.Font.Michroma
		label.TextScaled = true
		label.TextColor3 = Color3.fromRGB(235, 190, 60)
		label.Text = info.Name
		label.Parent = gui
		table.insert(pads, pad)
	end
end

local function buildBay(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	local box = layout.Bay
	local floor = part("MaintenanceBay", Vector3.new(box.Size.X, 0.4, box.Size.Z), origin * CFrame.new(box.Offset + Vector3.new(0, 0.2, 0)), folder, Enum.Material.DiamondPlate, Color3.fromRGB(80, 84, 90))
	floor:SetAttribute(Attributes.BaySupply, Config.Maintenance.BayMaxSupply)
	floor:SetAttribute(Attributes.BayMaxSupply, Config.Maintenance.BayMaxSupply)
	floor:AddTag(Config.Maintenance.BayTag)
	table.insert(bays, floor)
	local frameColor = Color3.fromRGB(200, 160, 50)
	local h = box.Size.Y
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			part("BayPillar", Vector3.new(1.2, h, 1.2), origin * CFrame.new(box.Offset + Vector3.new(sx * box.Size.X / 2, h / 2, sz * box.Size.Z / 2)), folder, Enum.Material.Metal, frameColor)
		end
		part("BayBeam", Vector3.new(1, 1, box.Size.Z), origin * CFrame.new(box.Offset + Vector3.new(sx * box.Size.X / 2, h, 0)), folder, Enum.Material.Metal, frameColor)
	end
	for _, sz in { -1, 1 } do
		part("BayBeam", Vector3.new(box.Size.X, 1, 1), origin * CFrame.new(box.Offset + Vector3.new(0, h, sz * box.Size.Z / 2)), folder, Enum.Material.Metal, frameColor)
	end
	local lamp = part("BayLamp", Vector3.new(2, 0.4, 2), origin * CFrame.new(box.Offset + Vector3.new(0, h - 0.6, 0)), folder, Enum.Material.Neon, Color3.fromRGB(255, 240, 210))
	local light = Instance.new("PointLight")
	light.Range = 40
	light.Brightness = 1.5
	light.Parent = lamp
	sign(folder, "MAINTENANCE BAY", origin.Position + box.Offset + Vector3.new(0, 0, box.Size.Z / 2 + 4), Vector3.new(0, 0, 1))
end

local function buildTargets(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	local combat = services.Combat
	for i, info in layout.Targets do
		local model = Instance.new("Model")
		model.Name = "TrainingDrone" .. i
		local base = origin * CFrame.new(info.Offset)
		part("Post", Vector3.new(0.8, 6, 0.8), base * CFrame.new(0, 3, 0), model, Enum.Material.Metal, Color3.fromRGB(70, 70, 70))
		local body = part("Body", Vector3.new(5, 4, 3), base * CFrame.new(0, 8, 0), model, Enum.Material.Metal, Color3.fromRGB(196, 92, 40))
		part("Stripe", Vector3.new(5.1, 0.6, 3.1), body.CFrame, model, Enum.Material.SmoothPlastic, Color3.fromRGB(240, 230, 210))
		local eye = part("Sensor", Vector3.new(1.6, 1, 0.3), body.CFrame * CFrame.new(0, 0.8, 1.6), model, Enum.Material.Neon, Color3.fromRGB(255, 80, 60))
		eye.CanCollide = false
		model.PrimaryPart = body
		model:SetAttribute(Attributes.TargetName, info.Name)
		model:SetAttribute(Attributes.TargetClass, "TRAINING TARGET")
		model:SetAttribute(Attributes.TargetMaxHealth, Config.TestRange.TargetHealth)
		model:SetAttribute(Attributes.TargetHealth, Config.TestRange.TargetHealth)
		model.Parent = folder
		model:AddTag(Config.Targeting.TargetTag)
		if combat then
			combat.RegisterTarget(model)
		end
	end
	local backstop = layout.Backstop
	part("Backstop", backstop.Size, origin * CFrame.new(backstop.Offset + Vector3.new(0, backstop.Size.Y / 2, 0)), folder, Enum.Material.Concrete, Color3.fromRGB(110, 108, 104))
end

local function buildProps(folder: Instance, origin: CFrame, layout: RangeLayout.Layout)
	for _, info in layout.Props do
		local p: Part
		if info.Kind == "Barrel" then
			p = part(info.Name, info.Size, origin * CFrame.new(info.Offset + Vector3.new(0, info.Size.X / 2, 0)) * CFrame.Angles(0, 0, math.rad(90)), folder, Enum.Material.Metal, Color3.fromRGB(60, 90, 120))
			p.Shape = Enum.PartType.Cylinder
		else
			p = part(info.Name, info.Size, origin * CFrame.new(info.Offset + Vector3.new(0, info.Size.Y / 2, 0)), folder, Enum.Material.WoodPlanks, Color3.fromRGB(150, 112, 70))
		end
		p.Anchored = false
		p:AddTag(PROP_TAG)
	end
end

function TestRange.Pads(): { BasePart }
	return table.clone(pads)
end

function TestRange.Bays(): { BasePart }
	return table.clone(bays)
end

function TestRange.Build()
	if Workspace:FindFirstChild("WalkerProvingGround") then
		return
	end
	local layout = RangeLayout.Build()
	local origin = CFrame.new(Config.TestRange.Origin)
	local folder = Instance.new("Folder")
	folder.Name = "WalkerProvingGround"

	buildGround(folder, origin, layout)
	local hub = layout.Hub
	part("Hub", Vector3.new(hub.Size.X, 0.3, hub.Size.Z), origin * CFrame.new(hub.Offset + Vector3.new(0, 0.15, 0)), folder, Enum.Material.Concrete, Color3.fromRGB(128, 128, 124))
	buildPads(folder, origin, layout)
	buildBay(folder, origin, layout)
	buildRocks(folder, origin, layout)
	buildRamps(folder, origin, layout)

	local spawnBox = layout.Spawn
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = "RangeSpawn"
	spawn.Anchored = true
	spawn.Size = spawnBox.Size
	spawn.CFrame = origin * CFrame.new(spawnBox.Offset + Vector3.new(0, spawnBox.Size.Y / 2 + 0.3, 0)) * CFrame.Angles(0, math.pi, 0)
	spawn.Material = Enum.Material.Metal
	spawn.Color = Color3.fromRGB(60, 64, 68)
	spawn.Neutral = true
	spawn.Duration = 0
	spawn.Parent = folder

	for _, info in layout.Signs do
		sign(folder, info.Text, origin.Position + info.Offset, info.Facing)
	end

	folder.Parent = Workspace
	-- Targets register with Combat once they are in the workspace.
	buildTargets(folder, origin, layout)
	buildProps(folder, origin, layout)
end

function TestRange.Init(registry: { [string]: any })
	services = registry
end

function TestRange.Start()
	if not Config.TestRange.Enabled then
		return
	end
	local ok, err = pcall(TestRange.Build)
	if not ok then
		warn("[Walker] TestRange build failed: " .. tostring(err))
	end
	local _ = CollectionService
end

return TestRange
