--!strict
-- Pilot terminal: one window with tabs, available on foot and while piloting
-- (Menu key; the Diagnostics key opens the Diagnostics tab). Every control
-- here sends a real request or command and shows the server's answer:
--   DEPLOYMENT    pads from ListPads -> Deploy / Store
--   MISSION       operation mode (OpMode command), training lessons
--   DIAGNOSTICS   component condition, repair at a maintenance bay (Repair)
--   CUSTOMIZE     presets, colours, lights, marking, attachments (ApplyCustomization)
--   STATISTICS    the pilot's saved statistics and level (GetProfile)
--   SETTINGS      every SettingsSchema field (SettingsController -> SaveSettings)
--   ADMIN         designation / classification (SetDesignation; admins only)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))
local Customization = require(Shared:WaitForChild("Sim"):WaitForChild("Customization"))
local SettingsSchema = require(Shared.Sim:WaitForChild("SettingsSchema"))
local Experience = require(Shared.Sim:WaitForChild("Experience"))
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local ProfileStore = require(Client:WaitForChild("ProfileStore"))
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local Widgets = require(script.Parent:WaitForChild("Widgets"))
local Format = require(script.Parent:WaitForChild("Format"))

local Menu = {}

local TABS = { "DEPLOYMENT", "MISSION", "DIAGNOSTICS", "CUSTOMIZE", "STATISTICS", "SETTINGS", "ADMIN" }
local STAT_LABELS: { [string]: string } = {
	Distance = "DISTANCE WALKED",
	TimePiloted = "TIME PILOTED",
	Deployments = "DEPLOYMENTS",
	EngineStarts = "ENGINE STARTS",
	Jumps = "JUMPS",
	ShotsFired = "SHOTS FIRED",
	Hits = "HITS",
	TargetsDestroyed = "TARGETS DESTROYED",
	WalkersDestroyed = "WALKERS DESTROYED",
	TimesDestroyed = "TIMES DESTROYED",
	DamageDealt = "DAMAGE DEALT",
	DamageReceived = "DAMAGE RECEIVED",
	Repairs = "REPAIRS",
	LessonsCompleted = "LESSONS COMPLETED",
}

local controllers: { [string]: any } = {}
local gui: ScreenGui? = nil
local window: Frame? = nil
local body: Frame? = nil
local statusLabel: TextLabel? = nil
local tabButtons: { [string]: Widgets.Button } = {}
local currentTab = "DEPLOYMENT"
local open = false
local isAdmin = false
local busy = false
local refreshers: { () -> () } = {}

local function setStatus(text: string, good: boolean?)
	local label = statusLabel
	if label then
		label.Text = text
		label.TextColor3 = if good == false then Theme.Colors.Danger elseif good then Theme.Colors.Good else Theme.Colors.TextDim
	end
end

-- Runs a request without blocking the UI and reports the server's answer.
local function request(name: string, args: { [string]: any }?, okText: string, after: ((any) -> ())?)
	if busy then
		return
	end
	busy = true
	setStatus("WORKING...")
	task.spawn(function()
		local response = Net.Request(name, args)
		busy = false
		if response.Ok then
			setStatus(okText, true)
			if after then
				after(response.Data)
			end
		else
			setStatus(response.Error or "REQUEST FAILED", false)
		end
	end)
end

local function command(name: string, args: { [string]: any }): boolean
	local walker = WalkerWatcher.Piloted() or WalkerWatcher.Owned()
	local id = if walker then walker:GetAttribute(Attributes.WalkerId) else nil
	if type(id) ~= "string" then
		setStatus("NO DEPLOYED WALKER", false)
		return false
	end
	Net.Command(id, name, args)
	setStatus("COMMAND SENT: " .. string.upper(name), true)
	return true
end

local function clearBody()
	table.clear(refreshers)
	local frame = body
	if frame then
		for _, child in frame:GetChildren() do
			if not child:IsA("UIListLayout") and not child:IsA("UIPadding") then
				child:Destroy()
			end
		end
	end
end

local function heading(text: string, order: number)
	Widgets.Label({ Text = text, Parent = body, LayoutOrder = order, Size = UDim2.new(1, 0, 0, 22), TextSize = 15, Color = Theme.Colors.Primary })
end

local function line(text: string, order: number, color: Color3?): TextLabel
	return Widgets.Label({ Text = text, Parent = body, LayoutOrder = order, Size = UDim2.new(1, 0, 0, 20), TextSize = 14, Color = color, Wrapped = true })
end

local function row(order: number, height: number?): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Row"
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.new(1, 0, 0, height or 34)
	frame.LayoutOrder = order
	frame.Parent = body
	Widgets.List(frame, 6, true)
	return frame
end

local function button(parent: Instance, text: string, width: number, onClick: () -> (), order: number?): Widgets.Button
	local b = Widgets.Button({ Name = text, Text = text, Parent = parent, Size = UDim2.new(0, width, 0, 30), LayoutOrder = order })
	b.Activated:Connect(onClick)
	return b
end

------------------------------------------------------------------------------
-- Tabs
------------------------------------------------------------------------------

local function deploymentTab()
	heading("DEPLOYMENT PADS", 1)
	local owned = WalkerWatcher.Owned()
	if owned then
		local power = tostring(owned:GetAttribute(Attributes.PowerState) or "?")
		line(string.format("DEPLOYED: %s  (%s)", tostring(owned:GetAttribute(Attributes.Designation) or "WALKER"), Format.StateLabel(power)), 2, Theme.Colors.Good)
		local r = row(3)
		button(r, "STORE WALKER", 180, function()
			request("Store", nil, "STORAGE SEQUENCE STARTED")
		end)
		line("Storing requires the engine to be off and the walker to be standing.", 4, Theme.Colors.TextDim)
	end
	local list = Instance.new("Frame")
	list.Name = "Pads"
	list.BackgroundTransparency = 1
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.Size = UDim2.new(1, 0, 0, 0)
	list.LayoutOrder = 10
	list.Parent = body
	Widgets.List(list, 4)
	Widgets.Label({ Text = "LOADING PADS...", Parent = list, Size = UDim2.new(1, 0, 0, 20), TextSize = 14 })
	task.spawn(function()
		local response = Net.Request("ListPads")
		if not list.Parent then
			return
		end
		list:ClearAllChildren()
		Widgets.List(list, 4)
		if not response.Ok or type(response.Data) ~= "table" or #response.Data == 0 then
			Widgets.Label({ Text = response.Error or "NO DEPLOYMENT PADS IN THIS PLACE", Parent = list, Size = UDim2.new(1, 0, 0, 20), TextSize = 14, Color = Theme.Colors.Warning })
			return
		end
		local root = nil
		local character = game:GetService("Players").LocalPlayer.Character
		if character then
			root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
		end
		for i, pad in response.Data do
			local r = Instance.new("Frame")
			r.BackgroundTransparency = 1
			r.Size = UDim2.new(1, 0, 0, 32)
			r.LayoutOrder = i
			r.Parent = list
			Widgets.List(r, 8, true)
			local distance = ""
			if root and typeof(pad.Position) == "Vector3" then
				distance = "  " .. Format.Distance((pad.Position - root.Position).Magnitude)
			end
			Widgets.Label({ Text = tostring(pad.Name or pad.Id) .. distance, Parent = r, Size = UDim2.new(0, 280, 1, 0), TextSize = 14 })
			local b = Widgets.Button({ Name = "Deploy", Text = "DEPLOY", Parent = r, Size = UDim2.new(0, 120, 0, 30) })
			b:SetEnabled(owned == nil, if owned then "ALREADY DEPLOYED" else nil)
			b.Activated:Connect(function()
				request("Deploy", { PadId = pad.Id }, "DEPLOYING - WALK TO THE PAD AND BOARD (F)")
			end)
		end
	end)
end

local function missionTab()
	heading("OPERATION MODE", 1)
	local walker = WalkerWatcher.Piloted() or WalkerWatcher.Owned()
	local currentMode = if walker then tostring(walker:GetAttribute(Attributes.OpMode) or "Combat") else nil
	line(if currentMode then "CURRENT: " .. Format.OpModeLabel(currentMode) else "DEPLOY A WALKER TO SET ITS MODE", 2)
	local r = row(3)
	for i, mode in Config.OpModes.Order do
		local b = button(r, string.upper(mode), 130, function()
			command("OpMode", { Mode = mode })
		end, i)
		b:SetActive(mode == currentMode)
		b:SetEnabled(walker ~= nil, "NO WALKER")
	end
	local rules = if currentMode then (Config.OpModes :: any)[currentMode] else nil
	if type(rules) == "table" then
		line(string.format("WEAPONS %s   SHIELD %s   SCAN %s   MOVEMENT %s   DAMAGE %s",
			if rules.Weapons then "ON" else "SAFE",
			if rules.Shield then "ON" else "OFF",
			if rules.Scan then "ON" else "OFF",
			if rules.Movement then "ON" else "LOCKED",
			if rules.DamageEnabled then "LIVE" else "SIMULATED"), 4, Theme.Colors.TextDim)
	end
	heading("TRAINING LESSONS (TRAINING MODE)", 10)
	local profile = ProfileStore.Get()
	if not profile or #profile.Lessons == 0 then
		line("NO LESSON DATA YET", 11, Theme.Colors.TextDim)
		return
	end
	for i, lesson in profile.Lessons do
		local color = if lesson.Complete then Theme.Colors.Good else Theme.Colors.Text
		line(string.format("%s %s - %s (%d/%d)", if lesson.Complete then "[DONE]" else "[    ]", lesson.Title, lesson.Description, math.floor(lesson.Progress), lesson.Goal), 11 + i, color)
	end
end

local function diagnosticsTab()
	heading("COMPONENT CONDITION", 1)
	local walker = WalkerWatcher.Piloted() or WalkerWatcher.Owned()
	if not walker then
		line("NO DEPLOYED WALKER", 2, Theme.Colors.TextDim)
		return
	end
	local bars: { [string]: Widgets.Bar } = {}
	for i, component in Config.Components.Order do
		local r = row(1 + i, 30)
		local bar = Widgets.Bar({ Name = component, Label = Format.ComponentLabel(component), Parent = r, Size = UDim2.new(0, 360, 0, 26), ShowValue = true })
		bars[component] = bar
		button(r, "REPAIR", 100, function()
			command("Repair", { Component = component })
		end)
	end
	local info = line("", 30, Theme.Colors.TextDim)
	local function refresh()
		for component, bar in bars do
			local hp = tonumber(walker:GetAttribute(Attributes.Health(component))) or 0
			local max = tonumber(walker:GetAttribute(Attributes.HealthMax(component))) or (Config.Components.MaxHealth :: any)[component] or 100
			local fraction = math.clamp(hp / math.max(max, 1), 0, 1)
			bar:SetValue(fraction, Format.Health(hp, max))
			bar:SetColor(if fraction < 0.3 then Theme.Colors.Danger elseif fraction < 0.6 then Theme.Colors.Warning else Theme.Colors.Good)
		end
		local temp = tonumber(walker:GetAttribute(Attributes.EngineTemp)) or 0
		local repairing = walker:GetAttribute(Attributes.Repairing)
		info.Text = string.format("ENGINE %s   %s", Format.Temp(temp),
			if type(repairing) == "string" and repairing ~= "" then "REPAIRING " .. Format.ComponentLabel(repairing) else "Repairs need Maintenance mode, the engine off and the walker parked on a maintenance bay.")
	end
	refresh()
	table.insert(refreshers, refresh)
end

local customDraft: Customization.Selection? = nil

local function customizationTab()
	local profile = ProfileStore.Get()
	local draft = customDraft
	if not draft then
		draft = (profile and profile.Customization and Customization.Validate(profile.Customization)) or Customization.Default()
		customDraft = draft
	end
	local sel = draft :: Customization.Selection
	heading("PRESETS", 1)
	local presets = row(2)
	for i, name in Customization.PresetOrder do
		local b = button(presets, string.upper(name), 120, function()
			customDraft = Customization.FromPreset(name)
			Menu.Show(currentTab)
		end, i)
		b:SetActive(sel.Preset == name)
	end
	local function swatches(title: string, palette: { Color3 }, key: string, order: number)
		heading(title, order)
		local r = row(order + 1, 30)
		for i, color in palette do
			local b = Widgets.Button({ Name = key .. i, Text = "", Parent = r, Size = UDim2.new(0, 28, 0, 28), LayoutOrder = i, Accent = color, Toggle = true })
			b.Instance.BackgroundColor3 = color
			b:SetActive((sel :: any)[key] == i)
			b.Activated:Connect(function()
				(sel :: any)[key] = i
				sel.Preset = "Custom"
				Menu.Show(currentTab)
			end)
		end
	end
	swatches("PRIMARY ARMOUR", Config.Customization.ArmorPalette, "Primary", 10)
	swatches("SECONDARY ARMOUR", Config.Customization.ArmorPalette, "Secondary", 20)
	swatches("ACCENT", Config.Customization.ArmorPalette, "Accent", 30)
	swatches("LIGHTS", Config.Customization.LightPalette, "Light", 40)
	heading("MARKING", 50)
	local marks = row(51)
	for i, marking in Config.Customization.Markings do
		local b = button(marks, string.upper(marking), 120, function()
			sel.Marking = marking
			sel.Preset = "Custom"
			Menu.Show(currentTab)
		end, i)
		b:SetActive(sel.Marking == marking)
	end
	heading("ATTACHMENTS", 60)
	local att = row(61)
	for i, name in Config.Customization.Attachments do
		local on = table.find(sel.Attachments, name) ~= nil
		local b = button(att, string.upper(name), 130, function()
			local index = table.find(sel.Attachments, name)
			if index then
				table.remove(sel.Attachments, index)
			else
				table.insert(sel.Attachments, name)
			end
			sel.Preset = "Custom"
			Menu.Show(currentTab)
		end, i)
		b:SetActive(on)
	end
	local actions = row(70)
	button(actions, "APPLY", 140, function()
		local valid, err = Customization.Validate(sel)
		if not valid then
			setStatus(err or "INVALID SELECTION", false)
			return
		end
		request("ApplyCustomization", { Selection = valid }, "CUSTOMIZATION SAVED", function()
			ProfileStore.Refresh()
		end)
	end)
	button(actions, "REVERT", 140, function()
		customDraft = nil
		Menu.Show(currentTab)
	end)
end

local function statisticsTab()
	local profile = ProfileStore.Get()
	if not profile then
		line("PROFILE LOADING...", 1, Theme.Colors.TextDim)
		ProfileStore.Refresh()
		return
	end
	local progress = Experience.FromXP(profile.XP)
	heading(string.format("PILOT LEVEL %d   %s", profile.Level, if progress.Max then "MAX" else string.format("%d / %d XP", math.floor(progress.IntoLevel), math.floor(progress.Needed))), 1)
	line("SERIAL " .. profile.Serial .. "   DATA " .. string.upper(profile.Persistence), 2, if profile.Persistence == "Online" then Theme.Colors.TextDim else Theme.Colors.Warning)
	local keys = {}
	for key in profile.Stats do
		table.insert(keys, key)
	end
	table.sort(keys)
	for i, key in keys do
		local value = profile.Stats[key]
		local text
		if key == "Distance" then
			text = Format.Distance(value)
		elseif key == "TimePiloted" then
			text = Format.Clock(value)
		else
			text = tostring(math.floor(value + 0.5))
		end
		line(string.format("%-22s %s", STAT_LABELS[key] or string.upper(key), text), 10 + i)
	end
	if #profile.Recent > 0 then
		heading("RECENT ACTIVITY", 100)
		for i, entry in profile.Recent do
			line(entry.Text, 100 + i, Theme.Colors.TextDim)
		end
	end
end

local function settingsTab()
	local settings = controllers.SettingsController
	if not settings then
		line("SETTINGS UNAVAILABLE", 1, Theme.Colors.Danger)
		return
	end
	for i, field in SettingsSchema.Fields do
		local r = row(i, 32)
		Widgets.Label({ Text = field.Label, Parent = r, Size = UDim2.new(0, 230, 1, 0), TextSize = 14, LayoutOrder = 1 })
		local value = settings.Get(field.Key)
		if field.Kind == "boolean" then
			local b = button(r, if value then "ON" else "OFF", 90, function()
				settings.Set(field.Key, not settings.Get(field.Key))
				Menu.Show(currentTab)
			end, 2)
			b:SetActive(value == true)
		else
			local step = field.Step or 0.05
			local valueLabel = Widgets.Label({ Text = Format.Fixed(tonumber(value) or 0, if step < 1 then 2 else 0), Parent = r, Size = UDim2.new(0, 70, 1, 0), TextSize = 14, LayoutOrder = 3 })
			local function nudge(direction: number)
				local current = tonumber(settings.Get(field.Key)) or field.Default
				local nextValue = math.clamp(current + direction * step, field.Min or -math.huge, field.Max or math.huge)
				settings.Set(field.Key, nextValue)
				valueLabel.Text = Format.Fixed(tonumber(settings.Get(field.Key)) or nextValue, if step < 1 then 2 else 0)
			end
			button(r, "-", 34, function()
				nudge(-1)
			end, 2)
			button(r, "+", 34, function()
				nudge(1)
			end, 4)
		end
	end
	local actions = row(100)
	button(actions, "RESET DEFAULTS", 170, function()
		settings.ResetDefaults()
		Menu.Show(currentTab)
	end)
	line("Settings save to your profile automatically.", 101, Theme.Colors.TextDim)
end

local function adminTab()
	if not isAdmin then
		line("ADMINISTRATOR ACCESS REQUIRED", 1, Theme.Colors.TextDim)
		return
	end
	heading("WALKER DESIGNATION", 1)
	local function input(placeholder: string, default: string, order: number): TextBox
		local box = Instance.new("TextBox")
		box.Name = placeholder
		box.PlaceholderText = placeholder
		box.Text = default
		box.ClearTextOnFocus = false
		box.Size = UDim2.new(0, 320, 0, 30)
		box.BackgroundColor3 = Theme.Colors.Panel
		box.TextColor3 = Theme.Colors.Text
		box.Font = Enum.Font.Code
		box.TextSize = 15
		box.LayoutOrder = order
		box.Parent = body
		return box
	end
	local walker = WalkerWatcher.Owned()
	local designation = input("DESIGNATION", tostring(if walker then walker:GetAttribute(Attributes.Designation) else Config.Identity.DefaultDesignation), 2)
	local classification = input("CLASSIFICATION", tostring(if walker then walker:GetAttribute(Attributes.Classification) else Config.Identity.DefaultClassification), 3)
	local actions = row(4)
	button(actions, "APPLY TO ALL WALKERS", 220, function()
		request("SetDesignation", { Designation = designation.Text, Classification = classification.Text }, "DESIGNATION UPDATED")
	end)
end

local BUILDERS: { [string]: () -> () } = {
	DEPLOYMENT = deploymentTab,
	MISSION = missionTab,
	DIAGNOSTICS = diagnosticsTab,
	CUSTOMIZE = customizationTab,
	STATISTICS = statisticsTab,
	SETTINGS = settingsTab,
	ADMIN = adminTab,
}

------------------------------------------------------------------------------
-- Window
------------------------------------------------------------------------------

local function build()
	if gui then
		return
	end
	local screen = Widgets.Screen("WalkerMenu", 20)
	screen.Enabled = false
	gui = screen
	local panel = Widgets.Panel({
		Name = "Terminal",
		Title = "PILOT TERMINAL",
		Size = UDim2.new(0, 760, 0, 560),
		Position = UDim2.fromScale(0.5, 0.5),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Parent = screen,
	})
	window = panel.Frame
	local tabs = Instance.new("Frame")
	tabs.Name = "Tabs"
	tabs.BackgroundTransparency = 1
	tabs.Size = UDim2.new(1, 0, 0, 32)
	tabs.Parent = panel.Content
	Widgets.List(tabs, 4, true)
	for i, name in TABS do
		local b = Widgets.Button({ Name = name, Text = name, Parent = tabs, Size = UDim2.new(0, 102, 0, 30), LayoutOrder = i, Toggle = true, TextSize = 12 })
		b.Activated:Connect(function()
			Menu.Show(name)
		end)
		tabButtons[name] = b
	end
	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "Body"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = UDim2.new(0, 0, 0, 40)
	scroll.Size = UDim2.new(1, 0, 1, -76)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new()
	scroll.ScrollBarThickness = 6
	scroll.Parent = panel.Content
	Widgets.List(scroll, 6)
	body = scroll :: any
	statusLabel = Widgets.Label({
		Name = "Status",
		Text = "",
		Parent = panel.Content,
		Position = UDim2.new(0, 0, 1, -28),
		Size = UDim2.new(1, -110, 0, 26),
		TextSize = 14,
		Color = Theme.Colors.TextDim,
	})
	local close = Widgets.Button({ Name = "Close", Text = "CLOSE", Parent = panel.Content, Size = UDim2.new(0, 100, 0, 28), Position = UDim2.new(1, -100, 1, -28) })
	close.Activated:Connect(function()
		Menu.SetOpen(false)
	end)
end

function Menu.Show(tab: string)
	build()
	currentTab = tab
	for name, b in tabButtons do
		b:SetActive(name == tab)
	end
	clearBody()
	local builder = BUILDERS[tab]
	if builder then
		local ok, err = pcall(builder)
		if not ok then
			setStatus("PAGE ERROR: " .. tostring(err), false)
		end
	end
end

function Menu.SetOpen(value: boolean, tab: string?)
	build()
	open = value
	local screen = gui :: ScreenGui
	screen.Enabled = value
	local input: any = controllers.InputController
	if input and input.SetCursorOverride then
		(input.SetCursorOverride :: any)("Menu", value)
	end
	if value then
		Menu.Show(tab or currentTab)
	end
end

function Menu.IsOpen(): boolean
	return open
end

-- Called by UiController every frame while open (live diagnostics).
function Menu.Update()
	if not open then
		return
	end
	for _, refresh in refreshers do
		refresh()
	end
end

function Menu.Init(registry: { [string]: any })
	controllers = registry
end

function Menu.Start()
	build()
	local input = controllers.InputController
	if input then
		input.Action:Connect(function(name: string)
			if name == "Menu" then
				Menu.SetOpen(not open)
			elseif name == "Diagnostics" then
				if open and currentTab == "DIAGNOSTICS" then
					Menu.SetOpen(false)
				else
					Menu.SetOpen(true, "DIAGNOSTICS")
				end
			end
		end)
	end
	ProfileStore.Changed:Connect(function(profile: any)
		isAdmin = profile.IsAdmin == true
		if open and (currentTab == "STATISTICS" or currentTab == "MISSION") then
			Menu.Show(currentTab)
		end
	end)
	WalkerWatcher.OwnedChanged:Connect(function()
		if open and currentTab == "DEPLOYMENT" then
			Menu.Show(currentTab)
		end
	end)
	task.spawn(function()
		local response = Net.Request("IsAdmin")
		isAdmin = response.Ok and response.Data == true
	end)
	game:GetService("RunService").Heartbeat:Connect(Menu.Update)
	local _ = Workspace
end

return Menu
