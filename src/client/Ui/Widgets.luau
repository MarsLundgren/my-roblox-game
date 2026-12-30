--!strict
-- Reusable UI building blocks in the walker style. Every panel module builds
-- its interface from these so look, scaling, opacity and button feedback stay
-- consistent. Global UI scale / opacity (pilot settings) apply to every screen
-- created with Widgets.Screen.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))

local Widgets = {}

type SoundHandler = (name: string) -> ()

local soundHandler: SoundHandler? = nil
local uiScale = 1
local uiOpacity = 1
local scaleObjects: { [UIScale]: boolean } = {}
local opacityTargets: { [GuiObject]: number } = {} -- base transparency per panel background

-- AudioController registers this so buttons play the cockpit UI sounds.
function Widgets.SetSoundHandler(handler: SoundHandler?)
	soundHandler = handler
end

local function playSound(name: string)
	if soundHandler then
		task.spawn(soundHandler, name)
	end
end
Widgets.PlaySound = playSound

-- Pilot settings ------------------------------------------------------------

function Widgets.SetScale(scale: number)
	uiScale = math.clamp(scale, 0.5, 2)
	for obj in scaleObjects do
		if obj.Parent then
			obj.Scale = uiScale
		else
			scaleObjects[obj] = nil
		end
	end
end

-- opacity 1 = panels at their designed transparency, lower = more see-through
function Widgets.SetOpacity(opacity: number)
	uiOpacity = math.clamp(opacity, 0.1, 1)
	for obj, base in opacityTargets do
		if obj.Parent then
			obj.BackgroundTransparency = 1 - (1 - base) * uiOpacity
		else
			opacityTargets[obj] = nil
		end
	end
end

function Widgets.GetOpacity(): number
	return uiOpacity
end

local function registerBackground(obj: GuiObject, baseTransparency: number)
	opacityTargets[obj] = baseTransparency
	obj.BackgroundTransparency = 1 - (1 - baseTransparency) * uiOpacity
end
Widgets.RegisterBackground = registerBackground

-- Screens -------------------------------------------------------------------

function Widgets.Screen(name: string, displayOrder: number?): ScreenGui
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local existing = playerGui:FindFirstChild(name)
	if existing then
		existing:Destroy()
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = name
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = displayOrder or 5
	local scale = Instance.new("UIScale")
	scale.Scale = uiScale
	scale.Parent = gui
	scaleObjects[scale] = true
	gui.Parent = playerGui
	return gui
end

-- Text ----------------------------------------------------------------------

export type LabelProps = {
	Name: string?,
	Text: string?,
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	TextSize: number?,
	Color: Color3?,
	Font: Font?,
	XAlignment: Enum.TextXAlignment?,
	YAlignment: Enum.TextYAlignment?,
	Wrapped: boolean?,
	Parent: Instance?,
	LayoutOrder: number?,
	RichText: boolean?,
}

function Widgets.Label(props: LabelProps): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = props.Name or "Label"
	label.BackgroundTransparency = 1
	label.Text = props.Text or ""
	label.Size = props.Size or UDim2.new(1, 0, 0, (props.TextSize or Theme.TextSize.Body) + 4)
	label.Position = props.Position or UDim2.new()
	label.AnchorPoint = props.AnchorPoint or Vector2.zero
	label.TextSize = props.TextSize or Theme.TextSize.Body
	label.TextColor3 = props.Color or Theme.Colors.Text
	label.FontFace = props.Font or Theme.Fonts.Body
	label.TextXAlignment = props.XAlignment or Enum.TextXAlignment.Left
	label.TextYAlignment = props.YAlignment or Enum.TextYAlignment.Center
	label.TextWrapped = props.Wrapped == true
	label.RichText = props.RichText == true
	label.LayoutOrder = props.LayoutOrder or 0
	label.Parent = props.Parent
	return label
end

-- Panels --------------------------------------------------------------------

local function bracket(parent: Instance, anchor: Vector2, color: Color3)
	local len = Theme.CornerBracket
	local thickness = 2
	local horizontal = Instance.new("Frame")
	horizontal.Name = "BracketH"
	horizontal.BorderSizePixel = 0
	horizontal.BackgroundColor3 = color
	horizontal.Size = UDim2.fromOffset(len, thickness)
	horizontal.AnchorPoint = anchor
	horizontal.Position = UDim2.fromScale(anchor.X, anchor.Y)
	horizontal.ZIndex = 5
	horizontal.Parent = parent
	local vertical = horizontal:Clone()
	vertical.Name = "BracketV"
	vertical.Size = UDim2.fromOffset(thickness, len)
	vertical.Parent = parent
end

export type PanelProps = {
	Name: string,
	Size: UDim2,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	Parent: Instance?,
	Title: string?,
	Accent: Color3?,
	Padding: number?,
	Alt: boolean?,
}

export type Panel = {
	Frame: Frame,
	Content: Frame,
	TitleLabel: TextLabel?,
	SetAccent: (self: Panel, color: Color3) -> (),
	SetTitle: (self: Panel, text: string) -> (),
}

function Widgets.Panel(props: PanelProps): Panel
	local accent = props.Accent or Theme.Colors.Primary
	local frame = Instance.new("Frame")
	frame.Name = props.Name
	frame.Size = props.Size
	frame.Position = props.Position or UDim2.new()
	frame.AnchorPoint = props.AnchorPoint or Vector2.zero
	frame.BackgroundColor3 = if props.Alt then Theme.Colors.PanelAlt else Theme.Colors.Panel
	frame.BorderSizePixel = 0
	registerBackground(frame, if props.Alt then Theme.Transparency.PanelAlt else Theme.Transparency.Panel)

	local stroke = Instance.new("UIStroke")
	stroke.Color = Theme.Colors.Stroke
	stroke.Thickness = Theme.StrokeThickness
	stroke.Transparency = Theme.Transparency.Stroke
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = frame

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 2)
	corner.Parent = frame

	local brackets = Instance.new("Folder")
	brackets.Name = "Brackets"
	brackets.Parent = frame
	for _, a in { Vector2.new(0, 0), Vector2.new(1, 0), Vector2.new(0, 1), Vector2.new(1, 1) } do
		bracket(brackets, a, accent)
	end

	local pad = props.Padding or Theme.Spacing
	local titleHeight = 0
	local titleLabel: TextLabel? = nil
	if props.Title then
		titleHeight = Theme.TextSize.Title + 8
		local bar = Instance.new("Frame")
		bar.Name = "TitleBar"
		bar.BorderSizePixel = 0
		bar.BackgroundColor3 = accent
		bar.BackgroundTransparency = 0.82
		bar.Size = UDim2.new(1, 0, 0, titleHeight)
		bar.Parent = frame
		titleLabel = Widgets.Label({
			Name = "Title",
			Text = props.Title,
			Font = Theme.Fonts.Title,
			TextSize = Theme.TextSize.Title,
			Color = accent,
			Size = UDim2.new(1, -pad * 2, 1, 0),
			Position = UDim2.fromOffset(pad, 0),
			Parent = bar,
		})
	end

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Position = UDim2.fromOffset(pad, titleHeight + pad)
	content.Size = UDim2.new(1, -pad * 2, 1, -(titleHeight + pad * 2))
	content.Parent = frame

	frame.Parent = props.Parent

	local panel = {
		Frame = frame,
		Content = content,
		TitleLabel = titleLabel,
	} :: any

	function panel.SetAccent(_self: Panel, color: Color3)
		for _, child in brackets:GetChildren() do
			(child :: Frame).BackgroundColor3 = color
		end
		local bar = frame:FindFirstChild("TitleBar") :: Frame?
		if bar then
			bar.BackgroundColor3 = color
		end
		if titleLabel then
			titleLabel.TextColor3 = color
		end
	end

	function panel.SetTitle(_self: Panel, text: string)
		if titleLabel then
			titleLabel.Text = text
		end
	end

	return panel :: Panel
end

function Widgets.List(parent: Instance, padding: number?, horizontal: boolean?): UIListLayout
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, padding or Theme.Spacing)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.FillDirection = if horizontal then Enum.FillDirection.Horizontal else Enum.FillDirection.Vertical
	layout.Parent = parent
	return layout
end

-- Buttons -------------------------------------------------------------------

export type ButtonState = "Normal" | "Hover" | "Pressed" | "Active" | "Disabled"

export type ButtonProps = {
	Name: string,
	Text: string,
	Size: UDim2?,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	Parent: Instance?,
	LayoutOrder: number?,
	TextSize: number?,
	Accent: Color3?,
	Hotkey: string?, -- shown as a small badge, e.g. "E"
	Toggle: boolean?, -- visually latches (Active) when SetActive(true)
}

export type Button = {
	Instance: TextButton,
	Activated: Signal.Signal,
	State: ButtonState,
	Enabled: boolean,
	Active: boolean,
	SetEnabled: (self: Button, enabled: boolean, reason: string?) -> (),
	SetActive: (self: Button, active: boolean) -> (),
	SetText: (self: Button, text: string) -> (),
	SetAccent: (self: Button, color: Color3) -> (),
	Destroy: (self: Button) -> (),
}

function Widgets.Button(props: ButtonProps): Button
	local accent = props.Accent or Theme.Colors.Primary
	local button = Instance.new("TextButton")
	button.Name = props.Name
	button.AutoButtonColor = false
	button.Text = ""
	button.Size = props.Size or UDim2.fromOffset(140, 30)
	button.Position = props.Position or UDim2.new()
	button.AnchorPoint = props.AnchorPoint or Vector2.zero
	button.LayoutOrder = props.LayoutOrder or 0
	button.BackgroundColor3 = Theme.Colors.PanelAlt
	button.BorderSizePixel = 0
	registerBackground(button, 0.3)

	local stroke = Instance.new("UIStroke")
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Thickness = 1.2
	stroke.Color = accent
	stroke.Transparency = 0.35
	stroke.Parent = button

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.BorderSizePixel = 0
	fill.BackgroundColor3 = accent
	fill.BackgroundTransparency = 1
	fill.Size = UDim2.fromScale(1, 1)
	fill.ZIndex = 1
	fill.Parent = button

	local label = Widgets.Label({
		Name = "Text",
		Text = props.Text,
		TextSize = props.TextSize or Theme.TextSize.Body,
		Font = Theme.Fonts.Bold,
		Color = accent,
		XAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.fromScale(1, 1),
		Parent = button,
	})
	label.ZIndex = 2

	if props.Hotkey then
		local badge = Widgets.Label({
			Name = "Hotkey",
			Text = props.Hotkey,
			TextSize = Theme.TextSize.Small - 1,
			Color = Theme.Colors.TextDim,
			XAlignment = Enum.TextXAlignment.Right,
			YAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(1, -4, 1, -2),
			Position = UDim2.fromOffset(0, 2),
			Parent = button,
		})
		badge.ZIndex = 3
	end

	local self = {
		Instance = button,
		Activated = Signal.new(),
		State = "Normal" :: ButtonState,
		Enabled = true,
		Active = false,
	} :: any
	local hovering = false
	local pressing = false
	local currentAccent = accent

	local function render()
		local state: ButtonState
		if not self.Enabled then
			state = "Disabled"
		elseif pressing then
			state = "Pressed"
		elseif self.Active then
			state = "Active"
		elseif hovering then
			state = "Hover"
		else
			state = "Normal"
		end
		self.State = state
		local color = if state == "Disabled" then Theme.Colors.Disabled else currentAccent
		stroke.Color = color
		local fillTarget = if state == "Pressed" then 0.45 elseif state == "Active" then 0.62 elseif state == "Hover" then 0.82 else 1
		TweenService:Create(fill, TweenInfo.new(0.08), { BackgroundTransparency = fillTarget }):Play()
		label.TextColor3 = if state == "Active" or state == "Pressed" then Theme.Colors.Text else color
		stroke.Transparency = if state == "Disabled" then 0.6 elseif state == "Hover" or state == "Active" then 0 else 0.35
		button.AutoButtonColor = false
	end

	button.MouseEnter:Connect(function()
		hovering = true
		if self.Enabled then
			playSound("UiHover")
		end
		render()
	end)
	button.MouseLeave:Connect(function()
		hovering = false
		pressing = false
		render()
	end)
	button.MouseButton1Down:Connect(function()
		if not self.Enabled then
			playSound("UiDenied")
			return
		end
		pressing = true
		render()
	end)
	button.MouseButton1Up:Connect(function()
		pressing = false
		render()
	end)
	button.Activated:Connect(function()
		if not self.Enabled then
			return
		end
		playSound("UiClick")
		self.Activated:Fire()
	end)

	function self.SetEnabled(_self: Button, enabled: boolean, _reason: string?)
		if self.Enabled == enabled then
			return
		end
		self.Enabled = enabled
		button.Active = enabled
		render()
	end

	function self.SetActive(_self: Button, active: boolean)
		if self.Active == active then
			return
		end
		self.Active = active
		render()
	end

	function self.SetText(_self: Button, text: string)
		label.Text = text
	end

	function self.SetAccent(_self: Button, color: Color3)
		currentAccent = color
		render()
	end

	function self.Destroy(_self: Button)
		self.Activated:Destroy()
		button:Destroy()
	end

	button.Parent = props.Parent
	render()
	return self :: Button
end

-- Bars ----------------------------------------------------------------------

export type BarProps = {
	Name: string,
	Label: string?,
	Size: UDim2?,
	Position: UDim2?,
	Parent: Instance?,
	LayoutOrder: number?,
	Color: Color3?,
	ShowValue: boolean?,
}

export type Bar = {
	Frame: Frame,
	SetValue: (self: Bar, fraction: number, text: string?) -> (),
	SetColor: (self: Bar, color: Color3) -> (),
	SetLabel: (self: Bar, text: string) -> (),
}

function Widgets.Bar(props: BarProps): Bar
	local frame = Instance.new("Frame")
	frame.Name = props.Name
	frame.BackgroundTransparency = 1
	frame.Size = props.Size or UDim2.new(1, 0, 0, 30)
	frame.Position = props.Position or UDim2.new()
	frame.LayoutOrder = props.LayoutOrder or 0

	local hasLabel = props.Label ~= nil
	local label = Widgets.Label({
		Name = "Label",
		Text = props.Label or "",
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		Size = UDim2.new(0.6, 0, 0, 14),
		Parent = frame,
	})
	local value = Widgets.Label({
		Name = "Value",
		Text = "",
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.Text,
		XAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.new(0.4, 0, 0, 14),
		Position = UDim2.fromScale(0.6, 0),
		Parent = frame,
	})
	if not hasLabel then
		label.Visible = false
	end

	local track = Instance.new("Frame")
	track.Name = "Track"
	track.BorderSizePixel = 0
	track.BackgroundColor3 = Theme.Colors.Background
	track.BackgroundTransparency = 0.3
	track.Position = UDim2.new(0, 0, 0, if hasLabel then 16 else 0)
	track.Size = UDim2.new(1, 0, 1, if hasLabel then -16 else 0)
	track.Parent = frame
	local trackStroke = Instance.new("UIStroke")
	trackStroke.Color = Theme.Colors.Stroke
	trackStroke.Transparency = 0.4
	trackStroke.Parent = track

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.BorderSizePixel = 0
	fill.BackgroundColor3 = props.Color or Theme.Colors.Primary
	fill.Size = UDim2.fromScale(0, 1)
	fill.Parent = track

	-- Segment ticks give the bar an instrument look.
	for i = 1, 9 do
		local tick = Instance.new("Frame")
		tick.Name = "Tick"
		tick.BorderSizePixel = 0
		tick.BackgroundColor3 = Theme.Colors.Background
		tick.BackgroundTransparency = 0.4
		tick.Size = UDim2.new(0, 1, 1, 0)
		tick.Position = UDim2.fromScale(i / 10, 0)
		tick.ZIndex = 2
		tick.Parent = track
	end

	frame.Parent = props.Parent

	local bar = { Frame = frame } :: any
	local showValue = props.ShowValue ~= false
	function bar.SetValue(_self: Bar, fraction: number, text: string?)
		local f = math.clamp(if fraction == fraction then fraction else 0, 0, 1)
		fill.Size = UDim2.fromScale(f, 1)
		if showValue then
			value.Text = text or string.format("%d%%", math.floor(f * 100 + 0.5))
		else
			value.Text = text or ""
		end
	end
	function bar.SetColor(_self: Bar, color: Color3)
		fill.BackgroundColor3 = color
	end
	function bar.SetLabel(_self: Bar, text: string)
		label.Text = text
		label.Visible = true
	end
	return bar :: Bar
end

-- Small status lamp (dot + text).
export type Lamp = { Frame: Frame, Set: (self: Lamp, color: Color3, text: string?) -> () }

function Widgets.Lamp(parent: Instance, text: string, layoutOrder: number?): Lamp
	local frame = Instance.new("Frame")
	frame.Name = "Lamp_" .. text
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.new(1, 0, 0, 18)
	frame.LayoutOrder = layoutOrder or 0
	local dot = Instance.new("Frame")
	dot.Name = "Dot"
	dot.BorderSizePixel = 0
	dot.Size = UDim2.fromOffset(8, 8)
	dot.Position = UDim2.new(0, 2, 0.5, -4)
	dot.BackgroundColor3 = Theme.Colors.Disabled
	dot.Parent = frame
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = dot
	local label = Widgets.Label({
		Name = "Text",
		Text = text,
		TextSize = Theme.TextSize.Small,
		Size = UDim2.new(1, -16, 1, 0),
		Position = UDim2.fromOffset(16, 0),
		Parent = frame,
	})
	frame.Parent = parent
	local lamp = { Frame = frame } :: any
	function lamp.Set(_self: Lamp, color: Color3, newText: string?)
		dot.BackgroundColor3 = color
		if newText then
			label.Text = newText
		end
	end
	return lamp :: Lamp
end

return Widgets
