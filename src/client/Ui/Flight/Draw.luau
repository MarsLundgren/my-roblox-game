--!strict
-- Small drawing primitives for the flight interfaces (reticles, brackets,
-- segment rings, lines). Everything is built once and then only has its
-- properties changed, so nothing here allocates instances per frame.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))
local Geometry = require(script.Parent.Geometry)

local Draw = {}

export type RectProps = {
	Name: string?,
	Parent: Instance?,
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	Color: Color3?,
	Transparency: number?,
	ZIndex: number?,
	Rotation: number?,
	Visible: boolean?,
}

-- Plain borderless frame.
function Draw.Rect(props: RectProps): Frame
	local frame = Instance.new("Frame")
	frame.Name = props.Name or "Rect"
	frame.BorderSizePixel = 0
	frame.Size = props.Size or UDim2.fromScale(1, 1)
	frame.Position = props.Position or UDim2.new()
	frame.AnchorPoint = props.AnchorPoint or Vector2.zero
	frame.BackgroundColor3 = props.Color or Theme.Colors.Primary
	frame.BackgroundTransparency = props.Transparency or 0
	frame.ZIndex = props.ZIndex or 1
	frame.Rotation = props.Rotation or 0
	frame.Visible = props.Visible ~= false
	frame.Parent = props.Parent
	return frame
end

-- Transparent container.
function Draw.Group(name: string, parent: Instance?, size: UDim2?, position: UDim2?, anchor: Vector2?): Frame
	return Draw.Rect({
		Name = name,
		Parent = parent,
		Size = size,
		Position = position,
		AnchorPoint = anchor,
		Transparency = 1,
	})
end

function Draw.Round(obj: GuiObject, radius: UDim?): UICorner
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius or UDim.new(1, 0)
	corner.Parent = obj
	return corner
end

function Draw.Stroke(obj: GuiObject, color: Color3, thickness: number, transparency: number?): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Color = color
	stroke.Thickness = thickness
	stroke.Transparency = transparency or 0
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = obj
	return stroke
end

-- Hollow circle (transparent fill + stroke).
function Draw.Ring(props: RectProps, thickness: number): (Frame, UIStroke)
	local frame = Draw.Rect(props)
	frame.BackgroundTransparency = 1
	Draw.Round(frame)
	local stroke = Draw.Stroke(frame, props.Color or Theme.Colors.Primary, thickness, props.Transparency)
	return frame, stroke
end

-- Corner brackets drawn inside `parent`'s bounds. Lengths are a fraction of
-- the parent's size so they follow it when it is resized.
export type Corners = {
	SetColor: (color: Color3) -> (),
	SetTransparency: (transparency: number) -> (),
	SetThickness: (pixels: number) -> (),
	SetLength: (fraction: number) -> (),
}

function Draw.Corners(parent: GuiObject, color: Color3, lengthFraction: number, thickness: number, zIndex: number?): Corners
	local horizontals: { Frame } = {}
	local verticals: { Frame } = {}
	for _, anchor in { Vector2.new(0, 0), Vector2.new(1, 0), Vector2.new(0, 1), Vector2.new(1, 1) } do
		table.insert(
			horizontals,
			Draw.Rect({
				Name = "CornerH",
				Parent = parent,
				AnchorPoint = anchor,
				Position = UDim2.fromScale(anchor.X, anchor.Y),
				Size = UDim2.new(lengthFraction, 0, 0, thickness),
				Color = color,
				ZIndex = zIndex,
			})
		)
		table.insert(
			verticals,
			Draw.Rect({
				Name = "CornerV",
				Parent = parent,
				AnchorPoint = anchor,
				Position = UDim2.fromScale(anchor.X, anchor.Y),
				Size = UDim2.new(0, thickness, lengthFraction, 0),
				Color = color,
				ZIndex = zIndex,
			})
		)
	end
	local length = lengthFraction
	local width = thickness
	local function each(fn: (Frame) -> ())
		for _, f in horizontals do
			fn(f)
		end
		for _, f in verticals do
			fn(f)
		end
	end
	local function resize()
		for _, f in horizontals do
			f.Size = UDim2.new(length, 0, 0, width)
		end
		for _, f in verticals do
			f.Size = UDim2.new(0, width, length, 0)
		end
	end
	return {
		SetColor = function(c: Color3)
			each(function(f)
				f.BackgroundColor3 = c
			end)
		end,
		SetTransparency = function(t: number)
			each(function(f)
				f.BackgroundTransparency = t
			end)
		end,
		SetThickness = function(px: number)
			if px ~= width then
				width = px
				resize()
			end
		end,
		SetLength = function(fraction: number)
			if fraction ~= length then
				length = fraction
				resize()
			end
		end,
	}
end

-- Ring of `count` radial segments filling `parent` (lights up clockwise from
-- the top). Used for lock progress and gauges.
export type SegmentRing = {
	Set: (fraction: number, lit: Color3, dim: Color3, dimTransparency: number) -> (),
}

function Draw.SegmentRing(parent: GuiObject, count: number, segment: Vector2, zIndex: number?): SegmentRing
	local frames: { Frame } = {}
	for i = 1, count do
		local p = Geometry.RingPoint(i, count)
		table.insert(
			frames,
			Draw.Rect({
				Name = "Segment" .. i,
				Parent = parent,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5 + 0.5 * p.X, 0.5 + 0.5 * p.Y),
				Size = UDim2.fromOffset(segment.X, segment.Y),
				Rotation = (i - 0.5) / count * 360,
				ZIndex = zIndex,
			})
		)
	end
	local lastLit = -1
	local lastColor: Color3? = nil
	return {
		Set = function(fraction: number, lit: Color3, dim: Color3, dimTransparency: number)
			local n = math.floor(math.clamp(fraction, 0, 1) * count + 1e-6)
			if n == lastLit and lastColor == lit then
				return
			end
			lastLit = n
			lastColor = lit
			for i, f in frames do
				if i <= n then
					f.BackgroundColor3 = lit
					f.BackgroundTransparency = 0
				else
					f.BackgroundColor3 = dim
					f.BackgroundTransparency = dimTransparency
				end
			end
		end,
	}
end

-- Places a thin frame (AnchorPoint 0.5) as a line from a to b in its
-- parent's pixel space.
function Draw.Line(frame: Frame, a: Vector2, b: Vector2, thickness: number)
	local delta = b - a
	local mid = (a + b) / 2
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.fromOffset(mid.X, mid.Y)
	frame.Size = UDim2.fromOffset(delta.Magnitude, thickness)
	frame.Rotation = math.deg(math.atan2(delta.Y, delta.X))
end

-- Press animation for a Widgets button: its caption briefly shrinks while
-- held (the fill flash and sounds come from Widgets itself).
function Draw.PressFeedback(button: TextButton)
	local caption = button:FindFirstChild("Text")
	if not (caption and caption:IsA("TextLabel")) then
		return
	end
	caption.AnchorPoint = Vector2.new(0.5, 0.5)
	caption.Position = UDim2.fromScale(0.5, 0.5)
	local scale = Instance.new("UIScale")
	scale.Name = "PressScale"
	scale.Parent = caption
	local down = TweenInfo.new(0.06, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local up = TweenInfo.new(0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	button.MouseButton1Down:Connect(function()
		if button.Active then
			TweenService:Create(scale, down, { Scale = 0.88 }):Play()
		end
	end)
	local function release()
		TweenService:Create(scale, up, { Scale = 1 }):Play()
	end
	button.MouseButton1Up:Connect(release)
	button.MouseLeave:Connect(release)
end

return Draw
