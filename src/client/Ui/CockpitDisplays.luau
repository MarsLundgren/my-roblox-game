--!strict
-- The four cockpit displays on the console of the walker this player pilots
-- (RigBuilder display parts "DisplayTargeting", "DisplaySystems",
-- "DisplayDamage", "DisplayNavigation"). Each is a SurfaceGui in PlayerGui
-- adorned to its part, so only the pilot renders it. All values come from
-- the walker's replicated attributes and the local controllers:
--   TARGETING   lock stage and progress, target name / class / range / health,
--               contacts in range, weapon heat and status
--   SYSTEMS     power state and sequence stage, engine temperature / output /
--               load, shield energy and state, gait mode, operation mode
--   DAMAGE      every component's condition, integrity, active emergencies
--   NAVIGATION  heading, speed vs limit, top-down contact plot (radar)
-- Displays are dark until the startup sequence reaches "Screens" and go dark
-- again at the shutdown "DisplaysOff" stage; failed targeting blanks the
-- targeting display; a damaged cockpit adds interference.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))
local RigBuilder = require(Shared:WaitForChild("Rig"):WaitForChild("RigBuilder"))

local Client = script.Parent.Parent
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local Format = require(script.Parent:WaitForChild("Format"))
local Api = require(script.Parent:WaitForChild("Flight"):WaitForChild("Api"))

local CockpitDisplays = {}

local PIXELS_PER_STUD = 120
local UPDATE_INTERVAL = 1 / 10
local RADAR_DOTS = 24

type Display = { Gui: SurfaceGui, Text: TextLabel, Title: TextLabel, Blank: Frame, Extra: Frame? }

local controllers: { [string]: any } = {}
local displays: { [string]: Display } = {}
local mounted: Model? = nil
local radarDots: { Frame } = {}
local accumulator = 0

local function label(parent: Instance, name: string, size: UDim2, position: UDim2, textSize: number, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = name
	l.BackgroundTransparency = 1
	l.Size = size
	l.Position = position
	l.Font = Enum.Font.Code
	l.TextSize = textSize
	l.TextColor3 = color
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.TextYAlignment = Enum.TextYAlignment.Top
	l.TextWrapped = true
	l.RichText = true
	l.Text = ""
	l.Parent = parent
	return l
end

local function unmount()
	for _, d in displays do
		d.Gui:Destroy()
	end
	table.clear(displays)
	table.clear(radarDots)
	mounted = nil
end

local function mount(model: Model)
	unmount()
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end
	for _, name in RigBuilder.DisplayNames do
		local part = model:FindFirstChild("Display" .. name, true)
		if part and part:IsA("BasePart") then
			local gui = Instance.new("SurfaceGui")
			gui.Name = "Cockpit" .. name
			gui.Adornee = part
			gui.Face = RigBuilder.DisplayFace
			gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
			gui.PixelsPerStud = PIXELS_PER_STUD
			gui.LightInfluence = 0
			gui.Brightness = 1.6
			gui.ResetOnSpawn = false
			gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
			local bg = Instance.new("Frame")
			bg.Name = "Screen"
			bg.Size = UDim2.fromScale(1, 1)
			bg.BackgroundColor3 = Theme.Colors.Background
			bg.BorderSizePixel = 0
			bg.Parent = gui
			local pad = Instance.new("UIPadding")
			pad.PaddingLeft = UDim.new(0.04, 0)
			pad.PaddingRight = UDim.new(0.04, 0)
			pad.PaddingTop = UDim.new(0.04, 0)
			pad.Parent = bg
			local title = label(bg, "Title", UDim2.new(1, 0, 0.13, 0), UDim2.new(), 18, Theme.Colors.Primary)
			title.Text = string.upper(name)
			local text = label(bg, "Body", UDim2.new(1, 0, 0.85, 0), UDim2.new(0, 0, 0.15, 0), 14, Theme.Colors.Text)
			local blank = Instance.new("Frame")
			blank.Name = "Off"
			blank.Size = UDim2.fromScale(1.2, 1.2)
			blank.Position = UDim2.fromScale(-0.1, -0.1)
			blank.BackgroundColor3 = Color3.new(0, 0, 0)
			blank.BorderSizePixel = 0
			blank.ZIndex = 10
			blank.Parent = bg
			local display: Display = { Gui = gui, Text = text, Title = title, Blank = blank, Extra = nil }
			if name == "Navigation" then
				local radar = Instance.new("Frame")
				radar.Name = "Radar"
				radar.AnchorPoint = Vector2.new(1, 1)
				radar.Position = UDim2.fromScale(1, 0.96)
				radar.Size = UDim2.fromScale(0.5, 0.62)
				radar.BackgroundColor3 = Theme.Colors.Panel
				radar.BorderSizePixel = 0
				radar.Parent = bg
				local ratio = Instance.new("UIAspectRatioConstraint")
				ratio.AspectRatio = 1
				ratio.Parent = radar
				local corner = Instance.new("UICorner")
				corner.CornerRadius = UDim.new(0.5, 0)
				corner.Parent = radar
				local stroke = Instance.new("UIStroke")
				stroke.Color = Theme.Colors.Stroke
				stroke.Parent = radar
				local me = Instance.new("Frame")
				me.Name = "Self"
				me.AnchorPoint = Vector2.new(0.5, 0.5)
				me.Position = UDim2.fromScale(0.5, 0.5)
				me.Size = UDim2.fromScale(0.05, 0.05)
				me.BackgroundColor3 = Theme.Colors.Good
				me.BorderSizePixel = 0
				me.Parent = radar
				for i = 1, RADAR_DOTS do
					local dot = Instance.new("Frame")
					dot.Name = "Contact" .. i
					dot.AnchorPoint = Vector2.new(0.5, 0.5)
					dot.Size = UDim2.fromScale(0.045, 0.045)
					dot.BorderSizePixel = 0
					dot.Visible = false
					dot.Parent = radar
					table.insert(radarDots, dot)
				end
				text.Size = UDim2.new(0.48, 0, 0.85, 0)
				display.Extra = radar
			end
			gui.Parent = playerGui
			displays[name] = display
		end
	end
	mounted = model
end

local function stageIndex(stages: { { Key: string, At: number, Label: string } }, key: string): number
	for i, stage in stages do
		if stage.Key == key then
			return i
		end
	end
	return 0
end

-- Whether the displays have power in this state / sequence stage.
local function powered(s: WalkerQuery.Snapshot): boolean
	if s.Power == "OPERATIONAL" then
		return true
	elseif s.Power == "STARTING" then
		return stageIndex(Config.Engine.StartupStages, s.SequenceStage) >= stageIndex(Config.Engine.StartupStages, "Screens")
	elseif s.Power == "SHUTTING_DOWN" then
		return stageIndex(Config.Engine.ShutdownStages, s.SequenceStage) < stageIndex(Config.Engine.ShutdownStages, "DisplaysOff")
	end
	return false
end

local function colorHex(c: Color3): string
	return string.format("#%02X%02X%02X", math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255))
end

local function tint(text: string, c: Color3): string
	return string.format('<font color="%s">%s</font>', colorHex(c), text)
end

local function fractionColor(f: number): Color3
	return if f < 0.3 then Theme.Colors.Danger elseif f < 0.6 then Theme.Colors.Warning else Theme.Colors.Good
end

local function bar(f: number, width: number): string
	local n = math.clamp(math.floor(f * width + 0.5), 0, width)
	return string.rep("|", n) .. string.rep(".", width - n)
end

local function scramble(text: string, amount: number): string
	if amount <= 0 then
		return text
	end
	local chars = {}
	for i = 1, #text do
		local ch = string.sub(text, i, i)
		if ch ~= "\n" and ch ~= " " and ch ~= "<" and ch ~= ">" and math.random() < amount * 0.25 then
			ch = string.char(math.random(33, 47))
		end
		chars[i] = ch
	end
	return table.concat(chars)
end

local function targetingText(s: WalkerQuery.Snapshot): string
	local lines = {}
	local state = Api.TargetState(controllers)
	if state.Stage == "None" then
		table.insert(lines, tint("NO TARGET", Theme.Colors.TextDim))
	else
		local color = if state.Stage == "Locked" then Theme.Colors.Locked else Theme.Colors.Warning
		table.insert(lines, tint(Format.LockStage(state.Stage, state.LockProgress), color))
		table.insert(lines, "[" .. bar(state.LockProgress, 16) .. "]")
		table.insert(lines, (state.Name or "UNKNOWN") .. "  " .. (state.Class or ""))
		if state.Distance then
			table.insert(lines, "RANGE " .. Format.Distance(state.Distance))
		end
		if state.Health and state.MaxHealth and state.MaxHealth > 0 then
			table.insert(lines, "CONDITION " .. Format.Percent(state.Health / state.MaxHealth))
		end
	end
	local targeting = controllers.TargetingController
	local contacts = if targeting then #targeting.Contacts() else 0
	table.insert(lines, "")
	table.insert(lines, string.format("CONTACTS IN RANGE  %d", contacts))
	local weapon = controllers.WeaponController
	local status = if weapon then weapon.Status() else "OFFLINE"
	table.insert(lines, "CANNON  " .. tint(status, if status == "READY" then Theme.Colors.Good else Theme.Colors.Warning))
	table.insert(lines, "HEAT [" .. bar(s.Heat, 16) .. "] " .. Format.Percent(s.Heat))
	return table.concat(lines, "\n")
end

local function systemsText(s: WalkerQuery.Snapshot): string
	local lines = {}
	table.insert(lines, tint(Format.StateLabel(s.State), Theme.Colors.Primary))
	if s.Power == "STARTING" or s.Power == "SHUTTING_DOWN" then
		table.insert(lines, Format.SequenceLabel(s.Power, s.SequenceStage))
	end
	local tempFraction = math.clamp(s.EngineTemp / Config.Engine.CriticalTemp, 0, 1)
	local tempColor = if s.EngineTemp >= Config.Engine.WarningTemp then Theme.Colors.Danger else Theme.Colors.Text
	table.insert(lines, "TEMP   " .. tint(Format.Temp(s.EngineTemp), tempColor) .. "  [" .. bar(tempFraction, 10) .. "]")
	table.insert(lines, "OUTPUT [" .. bar(s.EnginePower, 10) .. "] " .. Format.Percent(s.EnginePower))
	table.insert(lines, "LOAD   [" .. bar(s.EngineLoad, 10) .. "] " .. Format.Percent(s.EngineLoad))
	local shieldFraction = if s.ShieldMax > 0 then s.ShieldEnergy / s.ShieldMax else 0
	local shieldState = if s.ShieldFailed then tint("FAILED", Theme.Colors.Danger)
		elseif s.ShieldActive then tint("ACTIVE", Theme.Colors.Shield)
		else "OFF"
	table.insert(lines, "SHIELD [" .. bar(shieldFraction, 10) .. "] " .. shieldState)
	table.insert(lines, "GAIT   " .. Format.ModeLabel(s.MoveMode) .. (if s.Crouch then "  CROUCHED" else ""))
	table.insert(lines, "MODE   " .. Format.OpModeLabel(s.OpMode))
	return table.concat(lines, "\n")
end

local function damageText(s: WalkerQuery.Snapshot): string
	local lines = {}
	table.insert(lines, "INTEGRITY " .. tint(Format.Percent(s.Integrity), fractionColor(s.Integrity)))
	for _, component in Config.Components.Order do
		local hp = s.Health[component] or 0
		local max = s.HealthMax[component] or 1
		local f = math.clamp(hp / math.max(max, 1), 0, 1)
		table.insert(lines, string.format("%-10s [%s] %s", Format.ComponentLabel(component), bar(f, 8), tint(Format.Percent(f), fractionColor(f))))
	end
	if s.Emergency then
		table.insert(lines, tint("EMERGENCY MODE", Theme.Colors.Danger))
	end
	for _, flag in s.EmergencyFlags do
		table.insert(lines, tint("! " .. string.upper(flag), Theme.Colors.Warning))
	end
	if s.Repairing ~= "" then
		table.insert(lines, tint("REPAIRING " .. Format.ComponentLabel(s.Repairing), Theme.Colors.Good))
	end
	return table.concat(lines, "\n")
end

local function navigationText(s: WalkerQuery.Snapshot, root: BasePart): string
	local look = root.CFrame.LookVector
	local heading = (math.deg(math.atan2(look.X, -look.Z)) + 360) % 360
	local pilot = controllers.PilotController
	local velocity = if pilot then pilot.LocalVelocity() else root.AssemblyLinearVelocity
	local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local lines = {
		"HDG " .. Format.Heading(heading) .. " " .. Format.Cardinal(heading),
		"SPD " .. Format.Speed(speed),
		"LIM " .. Format.Speed(s.SpeedLimit),
		"ALT " .. Format.Distance(root.Position.Y),
	}
	local now = WalkerQuery.Now()
	if s.ScanUntil > now then
		table.insert(lines, tint("SCAN ACTIVE", Theme.Colors.Primary))
	end
	return table.concat(lines, "\n")
end

local function updateRadar(root: BasePart)
	local targeting = controllers.TargetingController
	local contacts = if targeting then targeting.Contacts() else {}
	local range = Config.Targeting.Range
	local frame = CFrame.new(root.Position) * CFrame.Angles(0, math.atan2(-root.CFrame.LookVector.X, -root.CFrame.LookVector.Z), 0)
	for i, dot in radarDots do
		local contact = contacts[i]
		if contact then
			local rel = frame:PointToObjectSpace(contact.Position)
			local x = math.clamp(rel.X / range, -1, 1)
			local z = math.clamp(rel.Z / range, -1, 1)
			dot.Position = UDim2.fromScale(0.5 + x * 0.48, 0.5 + z * 0.48)
			dot.BackgroundColor3 = if contact.IsWalker then Theme.Colors.Danger else Theme.Colors.Warning
			dot.Visible = true
		else
			dot.Visible = false
		end
	end
end

local function update()
	local model = mounted
	if not model or not model.Parent then
		return
	end
	local root = model:FindFirstChild("Root")
	if not root or not root:IsA("BasePart") then
		return
	end
	local s = WalkerQuery.Snapshot(model)
	local on = powered(s)
	local interference = math.clamp(s.Interference, 0, 1)
	local cockpit = math.clamp((s.Health.Cockpit or 1) / math.max(s.HealthMax.Cockpit or 1, 1), 0, 1)
	interference = math.max(interference, if cockpit < 0.5 then (0.5 - cockpit) * 1.2 else 0)
	for name, d in displays do
		d.Blank.Visible = not on
		if on then
			local text
			if name == "Targeting" then
				local targetingHp = s.Health.Targeting
				if targetingHp ~= nil and targetingHp <= 0 then
					text = tint("TARGETING SYSTEM FAILURE", Theme.Colors.Danger)
				else
					text = targetingText(s)
				end
			elseif name == "Systems" then
				text = systemsText(s)
			elseif name == "Damage" then
				text = damageText(s)
			else
				text = navigationText(s, root)
				updateRadar(root)
			end
			d.Text.Text = scramble(text, interference)
			d.Gui.Brightness = 1.6 * (1 - interference * 0.4 * math.random())
		end
	end
end

local function step(dt: number)
	local piloted = WalkerWatcher.Piloted()
	if piloted ~= mounted then
		if piloted then
			mount(piloted)
		else
			unmount()
		end
	end
	accumulator += dt
	if accumulator >= UPDATE_INTERVAL then
		accumulator = 0
		local ok, err = pcall(update)
		if not ok then
			warn("[WalkerUi] Cockpit displays: " .. tostring(err))
		end
	end
end

function CockpitDisplays.Init(registry: { [string]: any })
	controllers = registry
end

function CockpitDisplays.Start()
	RunService.Heartbeat:Connect(step)
end

return CockpitDisplays
