--!strict
-- Always-on overlay:
--   * notifications: server notices, XP, level-ups and lesson completions
--     (Net.Notify) as short-lived toasts, colour-coded by level;
--   * while piloting: the gun reticle where the gun actually points, the aim
--     point, a marker for every contact in range, and the target box with
--     the lock stage, lock progress, name, class, distance and health.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local ProfileStore = require(Client:WaitForChild("ProfileStore"))
local Widgets = require(script.Parent:WaitForChild("Widgets"))
local Format = require(script.Parent:WaitForChild("Format"))
local Api = require(script.Parent:WaitForChild("Flight"):WaitForChild("Api"))

local Overlay = {}

local MAX_TOASTS = 5
local TOAST_TIME = 4

local controllers: { [string]: any } = {}
local screen: ScreenGui
local toastList: Frame
local reticle: Frame
local aimDot: Frame
local targetBox: Frame
local targetLabel: TextLabel
local progressBar: Frame
local markers: { Frame } = {}

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function stroke(parent: Instance, color: Color3, thickness: number): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Parent = parent
	return s
end

local function box(name: string, size: number, color: Color3, parent: Instance): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Size = UDim2.fromOffset(size, size)
	f.BackgroundTransparency = 1
	f.Visible = false
	f.Parent = parent
	stroke(f, color, 2)
	return f
end

------------------------------------------------------------------------------
-- Toasts
------------------------------------------------------------------------------

local function toast(text: string, color: Color3)
	local frame = Instance.new("Frame")
	frame.Name = "Toast"
	frame.BackgroundColor3 = Theme.Colors.Panel
	frame.BackgroundTransparency = 0.15
	frame.Size = UDim2.new(1, 0, 0, 30)
	frame.LayoutOrder = -math.floor(os.clock() * 1000)
	corner(frame, 4)
	stroke(frame, color, 1)
	Widgets.Label({
		Text = text,
		Parent = frame,
		Size = UDim2.new(1, -16, 1, 0),
		Position = UDim2.fromOffset(8, 0),
		TextSize = 15,
		Color = color,
	})
	frame.Parent = toastList
	local toasts: { Frame } = {}
	for _, child in toastList:GetChildren() do
		if child:IsA("Frame") then
			table.insert(toasts, child :: Frame)
		end
	end
	table.sort(toasts, function(a: Frame, b: Frame)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i = MAX_TOASTS + 1, #toasts do
		toasts[i]:Destroy()
	end
	task.delay(TOAST_TIME, function()
		if frame.Parent then
			frame:Destroy()
		end
	end)
end

local function onNotify(kind: string, data: { [string]: any })
	if kind == "Notice" and type(data.Text) == "string" then
		local level = data.Level
		local color = if level == "Critical" or level == "Error" then Theme.Colors.Danger
			elseif level == "Warning" then Theme.Colors.Warning
			elseif level == "Success" then Theme.Colors.Good
			else Theme.Colors.Text
		toast(string.upper(data.Text), color)
	elseif kind == "XP" and type(data.Amount) == "number" then
		local reason = if type(data.Reason) == "string" then " " .. string.upper(data.Reason) else ""
		toast(string.format("+%d XP%s", math.floor(data.Amount), reason), Theme.Colors.Primary)
	elseif kind == "LevelUp" and type(data.Level) == "number" then
		toast(string.format("PILOT LEVEL %d REACHED", data.Level), Theme.Colors.Good)
	elseif kind == "Lesson" and data.Complete == true then
		local title = "LESSON"
		local profile = ProfileStore.Get()
		if profile then
			for _, lesson in profile.Lessons do
				if lesson.Id == data.Id then
					title = lesson.Title
				end
			end
		end
		toast("TRAINING COMPLETE: " .. string.upper(title), Theme.Colors.Good)
	end
end

------------------------------------------------------------------------------
-- Targeting overlay
------------------------------------------------------------------------------

local STAGE_COLOR: { [string]: Color3 } = {
	Detected = Theme.Colors.Primary,
	Acquiring = Theme.Colors.Warning,
	Locking = Theme.Colors.Warning,
	Locked = Theme.Colors.Locked,
	Lost = Theme.Colors.TextDim,
}

local function hideTargeting()
	reticle.Visible = false
	aimDot.Visible = false
	targetBox.Visible = false
	for _, m in markers do
		m.Visible = false
	end
end

local function toScreen(camera: Camera, point: Vector3): Vector2?
	local v, inFront = camera:WorldToViewportPoint(point)
	if not inFront then
		return nil
	end
	local inset = game:GetService("GuiService"):GetGuiInset()
	return Vector2.new(v.X, v.Y - inset.Y)
end

local function step()
	local walker = WalkerWatcher.Piloted()
	local camera = Workspace.CurrentCamera
	local menu = controllers.MenuController
	if not walker or not camera or (menu and menu.IsOpen()) or walker:GetAttribute("PowerState") ~= "OPERATIONAL" then
		hideTargeting()
		return
	end
	local aim = Api.Aim(controllers)
	if aim then
		local gunScreen = toScreen(camera, aim.GunPoint)
		reticle.Visible = gunScreen ~= nil
		if gunScreen then
			reticle.Position = UDim2.fromOffset(gunScreen.X, gunScreen.Y)
			local s = reticle:FindFirstChildOfClass("UIStroke")
			if s then
				s.Color = if aim.Limited then Theme.Colors.Warning else Theme.Colors.Primary
			end
		end
		local aimScreen = toScreen(camera, aim.AimPoint)
		aimDot.Visible = aimScreen ~= nil
		if aimScreen then
			aimDot.Position = UDim2.fromOffset(aimScreen.X, aimScreen.Y)
		end
	else
		reticle.Visible = false
		aimDot.Visible = false
	end

	-- Contact markers.
	local targeting = controllers.TargetingController
	local contacts = if targeting then targeting.Contacts() else {}
	local state = Api.TargetState(controllers)
	local used = 0
	for _, contact in contacts do
		if contact.Key ~= state.TargetId then
			local p = toScreen(camera, contact.Position)
			if p then
				used += 1
				local m = markers[used]
				if not m then
					m = box("Contact", 14, Theme.Colors.TextDim, screen)
					m.Rotation = 45
					markers[used] = m
				end
				m.Position = UDim2.fromOffset(p.X, p.Y)
				m.Visible = true
				local s = m:FindFirstChildOfClass("UIStroke")
				if s then
					s.Color = if contact.Visible then Theme.Colors.Primary else Theme.Colors.TextDim
				end
			end
		end
	end
	for i = used + 1, #markers do
		markers[i].Visible = false
	end

	-- Current target.
	local target = state.Target
	local position = if target and target.PrimaryPart then target.PrimaryPart.Position elseif target then target:GetPivot().Position else nil
	local p = if position then toScreen(camera, position) else nil
	if state.Stage == "None" or not p then
		targetBox.Visible = false
		return
	end
	local color = STAGE_COLOR[state.Stage] or Theme.Colors.Primary
	targetBox.Visible = true
	targetBox.Position = UDim2.fromOffset(p.X, p.Y)
	local s = targetBox:FindFirstChildOfClass("UIStroke")
	if s then
		s.Color = color
		s.Thickness = if state.Stage == "Locked" then 3 else 2
	end
	targetBox.Rotation = if state.Stage == "Locked" then 0 else (1 - state.LockProgress) * 45
	progressBar.Size = UDim2.new(state.LockProgress, 0, 1, 0)
	progressBar.BackgroundColor3 = color
	local health = ""
	if state.Health and state.MaxHealth and state.MaxHealth > 0 then
		health = "  " .. Format.Percent(state.Health / state.MaxHealth)
	end
	targetLabel.Text = string.format("%s\n%s  %s%s\n%s",
		state.Name or "UNKNOWN",
		state.Class or "",
		if state.Distance then Format.Distance(state.Distance) else "",
		health,
		Format.LockStage(state.Stage, state.LockProgress))
	targetLabel.TextColor3 = color
end

function Overlay.Init(registry: { [string]: any })
	controllers = registry
end

function Overlay.Start()
	screen = Widgets.Screen("WalkerOverlay", 8)
	toastList = Instance.new("Frame")
	toastList.Name = "Toasts"
	toastList.BackgroundTransparency = 1
	toastList.AnchorPoint = Vector2.new(0.5, 0)
	toastList.Position = UDim2.new(0.5, 0, 0, 96)
	toastList.Size = UDim2.new(0, 460, 0, 200)
	toastList.Parent = screen
	local layout = Widgets.List(toastList, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder

	reticle = box("GunReticle", 30, Theme.Colors.Primary, screen)
	corner(reticle, 15)
	aimDot = Instance.new("Frame")
	aimDot.Name = "AimPoint"
	aimDot.AnchorPoint = Vector2.new(0.5, 0.5)
	aimDot.Size = UDim2.fromOffset(4, 4)
	aimDot.BackgroundColor3 = Theme.Colors.Text
	aimDot.BorderSizePixel = 0
	aimDot.Visible = false
	aimDot.Parent = screen
	corner(aimDot, 2)

	targetBox = box("TargetBox", 46, Theme.Colors.Primary, screen)
	local info = Instance.new("Frame")
	info.Name = "Info"
	info.BackgroundTransparency = 1
	info.Position = UDim2.new(1, 14, 0, -6)
	info.Size = UDim2.fromOffset(200, 64)
	info.Parent = targetBox
	targetLabel = Widgets.Label({ Text = "", Parent = info, Size = UDim2.new(1, 0, 0, 54), TextSize = 13, YAlignment = Enum.TextYAlignment.Top, Wrapped = true })
	local track = Instance.new("Frame")
	track.Name = "LockTrack"
	track.BackgroundColor3 = Theme.Colors.Disabled
	track.BorderSizePixel = 0
	track.Position = UDim2.new(0, 0, 0, 58)
	track.Size = UDim2.new(1, 0, 0, 4)
	track.Parent = info
	progressBar = Instance.new("Frame")
	progressBar.Name = "Progress"
	progressBar.BorderSizePixel = 0
	progressBar.Size = UDim2.new(0, 0, 1, 0)
	progressBar.Parent = track

	Net.Notify:Connect(onNotify)
	RunService.RenderStepped:Connect(step)
end

return Overlay
