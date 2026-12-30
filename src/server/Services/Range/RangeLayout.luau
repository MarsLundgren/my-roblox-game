--!strict
-- Pure layout of the demonstration range ("WALKER PROVING GROUND"). Offsets are
-- relative to Config.TestRange.Origin on the ground plane (Y = 0 is ground level,
-- -Z points down the firing lane). Every height or slope that is meant to test a
-- movement limit is derived from Config so the course stays meaningful when tuning
-- changes. TestRange turns this description into terrain and parts.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)

local RangeLayout = {}

export type Box = { Name: string, Offset: Vector3, Size: Vector3 } -- Offset = centre on the ground (XZ), Size = footprint/height
export type Ramp = {
	Name: string,
	Offset: Vector3, -- low end of the ramp surface (centre of its bottom edge)
	Width: number,
	Angle: number, -- degrees
	Height: number, -- rise to the platform
	Length: number, -- along the slope
	Run: number, -- horizontal length
	Platform: Vector3, -- platform footprint (X, height, Z)
	Climbable: boolean,
}
export type Ledge = { Name: string, Offset: Vector3, Size: Vector3, Climbable: boolean }
export type Target = { Name: string, Offset: Vector3 }
export type Prop = { Name: string, Kind: string, Offset: Vector3, Size: Vector3 }
export type Pad = { Id: string, Name: string, Offset: Vector3 }

export type Layout = {
	GroundCenter: Vector3, -- centre of the ground slab (offset from the origin)
	GroundSize: number,
	GroundDepth: number,
	Hub: Box,
	PadSize: Vector3,
	Pads: { Pad },
	Spawn: Box,
	Bay: Box,
	Sand: Box,
	Mud: Box,
	Rocks: Box,
	RockCount: number,
	Water: Box, -- inner basin; Size.Y = water depth
	WaterRim: number, -- rim height (climbable)
	WaterRimThickness: number,
	Ramps: { Ramp },
	Ledges: { Ledge },
	Targets: { Target },
	Backstop: Box,
	Props: { Prop },
	Signs: { { Text: string, Offset: Vector3, Facing: Vector3 } },
}

-- Ramp geometry for a slope of `angle` degrees rising `height` studs.
function RangeLayout.RampGeometry(angle: number, height: number): (number, number)
	local radians = math.rad(angle)
	local length = height / math.sin(radians)
	return length, length * math.cos(radians)
end

-- The plank CFrame (centre) for a ramp whose surface starts at `lowEnd` and rises
-- towards -Z, with a plank of `thickness` below the surface.
function RangeLayout.RampPlankCFrame(lowEnd: Vector3, angle: number, length: number, thickness: number): CFrame
	local radians = math.rad(angle)
	-- Surface midpoint, then drop half the thickness along the surface normal.
	local surfaceMid = lowEnd + Vector3.new(0, math.sin(radians), -math.cos(radians)) * (length * 0.5)
	local normal = Vector3.new(0, math.cos(radians), math.sin(radians))
	return CFrame.new(surfaceMid - normal * (thickness * 0.5)) * CFrame.Angles(radians, 0, 0)
end

local function pad2(n: number): string
	return string.format("%02d", n)
end

-- Positions for `count` training targets spread over the firing lane (rows of three).
function RangeLayout.TargetOffsets(count: number): { Vector3 }
	local out = {}
	local rows = math.max(1, math.ceil(count / 3))
	local rowSpacing = if rows > 1 then math.min(55, 120 / (rows - 1)) else 0
	for i = 1, count do
		local row = (i - 1) // 3
		local column = (i - 1) % 3
		local x = (column - 1) * 45 + (if row % 2 == 1 then 18 else 0)
		local z = -100 - row * rowSpacing - column * 10
		table.insert(out, Vector3.new(x, 0, z))
	end
	return out
end

function RangeLayout.Build(): Layout
	local maxSlope = Config.Movement.MaxSlopeAngle
	local maxStep = Config.Movement.MaxStepUp

	-- Slopes: one comfortably inside the limit, one clearly beyond it.
	local gentleAngle = math.floor(maxSlope * 0.6 + 0.5)
	local steepAngle = math.min(70, math.floor(maxSlope + 16 + 0.5))
	local rampHeight = 8
	local gentleLength, gentleRun = RangeLayout.RampGeometry(gentleAngle, rampHeight)
	local steepLength, steepRun = RangeLayout.RampGeometry(steepAngle, rampHeight)

	-- Ledges: three climbable steps of 1-2 studs (all below MaxStepUp) and one wall that is not.
	local stepHeights = { 1.0, 1.5, math.min(2.0, maxStep * 0.9) }
	local ledges: { Ledge } = {}
	for i, height in stepHeights do
		table.insert(ledges, {
			Name = "Step" .. pad2(i),
			Offset = Vector3.new(-72 + (i - 1) * 20, 0, -20),
			Size = Vector3.new(14, height, 12),
			Climbable = height <= maxStep,
		})
	end
	local wallHeight = math.ceil(maxStep + 2.5)
	table.insert(ledges, {
		Name = "BarrierWall",
		Offset = Vector3.new(52, 0, -20),
		Size = Vector3.new(24, wallHeight, 2),
		Climbable = wallHeight <= maxStep,
	})

	local targets: { Target } = {}
	for i, offset in RangeLayout.TargetOffsets(Config.TestRange.TrainingTargets) do
		table.insert(targets, { Name = "TRAINING DRONE " .. pad2(i), Offset = offset })
	end

	local props: { Prop } = {}
	local propCenter = Vector3.new(58, 0, 100)
	local propSpots = {
		{ "Crate", Vector3.new(-5, 0, -4), Vector3.new(3, 3, 3) },
		{ "Crate", Vector3.new(-1, 0, -5), Vector3.new(2.4, 2.4, 2.4) },
		{ "Crate", Vector3.new(3, 0, -4), Vector3.new(3, 3, 3) },
		{ "Crate", Vector3.new(-4, 3.4, -4), Vector3.new(2, 2, 2) },
		{ "Barrel", Vector3.new(-5, 0, 1), Vector3.new(2.6, 2, 2) },
		{ "Barrel", Vector3.new(-2, 0, 2), Vector3.new(2.6, 2, 2) },
		{ "Barrel", Vector3.new(1, 0, 1), Vector3.new(2.6, 2, 2) },
		{ "Barrel", Vector3.new(4, 0, 2), Vector3.new(2.6, 2, 2) },
		{ "Crate", Vector3.new(2, 0, 6), Vector3.new(2.4, 2.4, 2.4) },
		{ "Barrel", Vector3.new(-2, 0, 6), Vector3.new(2.6, 2, 2) },
	}
	for i, spot in propSpots do
		local kind = spot[1] :: string
		table.insert(props, {
			Name = "Range" .. kind .. pad2(i),
			Kind = kind,
			Offset = propCenter + (spot[2] :: Vector3),
			Size = spot[3] :: Vector3,
		})
	end

	local pads: { Pad } = {}
	for i, x in { -36, 0, 36 } do
		table.insert(pads, { Id = "PAD-" .. pad2(i), Name = "DEPLOY PAD " .. pad2(i), Offset = Vector3.new(x, 0, 45) })
	end

	local north = Vector3.new(0, 0, 1) -- signs face the hub / spawn side (+Z)
	return {
		GroundCenter = Vector3.new(0, 0, -80),
		GroundSize = 460,
		GroundDepth = 16,
		Hub = { Name = "Hub", Offset = Vector3.new(0, 0, 66), Size = Vector3.new(132, 0, 92) },
		PadSize = Vector3.new(22, 1, 22),
		Pads = pads,
		Spawn = { Name = "Spawn", Offset = Vector3.new(0, 0, 100), Size = Vector3.new(10, 1, 10) },
		Bay = { Name = "MaintenanceBay", Offset = Vector3.new(96, 0, 60), Size = Vector3.new(28, 26, 28) },
		Sand = { Name = "SandPatch", Offset = Vector3.new(-120, 0, 0), Size = Vector3.new(48, 0, 48) },
		Mud = { Name = "MudPatch", Offset = Vector3.new(-120, 0, 72), Size = Vector3.new(40, 0, 40) },
		Rocks = { Name = "RockField", Offset = Vector3.new(-130, 0, -90), Size = Vector3.new(56, 0, 56) },
		RockCount = 22,
		Water = { Name = "WaterPool", Offset = Vector3.new(132, 0, -8), Size = Vector3.new(36, 1.2, 28) },
		WaterRim = math.min(1.6, maxStep * 0.7),
		WaterRimThickness = 1.5,
		Ramps = {
			{
				Name = "GentleSlope",
				Offset = Vector3.new(96, 0, -60),
				Width = 16,
				Angle = gentleAngle,
				Height = rampHeight,
				Length = gentleLength,
				Run = gentleRun,
				Platform = Vector3.new(18, rampHeight, 18),
				Climbable = gentleAngle <= maxSlope,
			},
			{
				Name = "SteepSlope",
				Offset = Vector3.new(140, 0, -60),
				Width = 16,
				Angle = steepAngle,
				Height = rampHeight,
				Length = steepLength,
				Run = steepRun,
				Platform = Vector3.new(18, rampHeight, 18),
				Climbable = steepAngle <= maxSlope,
			},
		},
		Ledges = ledges,
		Targets = targets,
		Backstop = { Name = "Backstop", Offset = Vector3.new(0, 0, -262), Size = Vector3.new(230, 16, 8) },
		Props = props,
		Signs = {
			{ Text = "WALKER PROVING GROUND", Offset = Vector3.new(-22, 0, 112), Facing = north },
			{ Text = "FIRING LANE  >>  TRAINING DRONES", Offset = Vector3.new(0, 0, -78), Facing = north },
		},
	}
end

-- Axis-aligned XZ footprint (min, max) of a box-like feature.
function RangeLayout.Footprint(offset: Vector3, size: Vector3): (Vector2, Vector2)
	local half = Vector2.new(size.X * 0.5, size.Z * 0.5)
	local centre = Vector2.new(offset.X, offset.Z)
	return centre - half, centre + half
end

-- Footprints of every major feature (used to make sure nothing overlaps).
function RangeLayout.Footprints(layout: Layout): { { Name: string, Min: Vector2, Max: Vector2 } }
	local out = {}
	local function add(name: string, offset: Vector3, size: Vector3)
		local minV, maxV = RangeLayout.Footprint(offset, size)
		table.insert(out, { Name = name, Min = minV, Max = maxV })
	end
	for _, pad in layout.Pads do
		add(pad.Id, pad.Offset, layout.PadSize)
	end
	add("Spawn", layout.Spawn.Offset, layout.Spawn.Size)
	add("Bay", layout.Bay.Offset, layout.Bay.Size)
	add("Sand", layout.Sand.Offset, layout.Sand.Size)
	add("Mud", layout.Mud.Offset, layout.Mud.Size)
	add("Rocks", layout.Rocks.Offset, layout.Rocks.Size)
	local rim = layout.WaterRimThickness * 2
	add("Water", layout.Water.Offset, layout.Water.Size + Vector3.new(rim, 0, rim))
	for _, ramp in layout.Ramps do
		local total = ramp.Run + ramp.Platform.Z
		add(ramp.Name, ramp.Offset + Vector3.new(0, 0, -total * 0.5), Vector3.new(math.max(ramp.Width, ramp.Platform.X), 0, total))
	end
	for _, ledge in layout.Ledges do
		add(ledge.Name, ledge.Offset, ledge.Size)
	end
	for _, target in layout.Targets do
		add(target.Name, target.Offset, Vector3.new(6, 0, 6))
	end
	add("Backstop", layout.Backstop.Offset, layout.Backstop.Size)
	local propMin, propMax = Vector2.new(math.huge, math.huge), Vector2.new(-math.huge, -math.huge)
	for _, prop in layout.Props do
		local a, b = RangeLayout.Footprint(prop.Offset, prop.Size)
		propMin = propMin:Min(a)
		propMax = propMax:Max(b)
	end
	table.insert(out, { Name = "Props", Min = propMin, Max = propMax })
	return out
end

function RangeLayout.Overlaps(aMin: Vector2, aMax: Vector2, bMin: Vector2, bMax: Vector2): boolean
	return aMin.X < bMax.X and bMin.X < aMax.X and aMin.Y < bMax.Y and bMin.Y < aMax.Y
end

return RangeLayout
