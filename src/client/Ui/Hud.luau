--!strict
-- Main flight HUD. Four docked groups, all fed from the piloted walker's
-- replicated attributes (FrameData snapshot) and the local physics velocity:
--   * top centre    : display State, startup/shutdown stage, op mode, scan, persistence status
--   * bottom left   : engine status, temperature / power / load bars, hull integrity
--   * bottom centre : speed vs SpeedLimit, gait mode with blend, crouch, jump readiness
--   * bottom right  : weapon heat + OVERHEATED/JAMMED, shield energy + state, scan
-- The cockpit button bar (CockpitControls) sits below the bottom groups; the
-- emergency list (EmergencyOverlay) below the status strip.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))
local Maid = require(Shared:WaitForChild("Util"):WaitForChild("Maid"))
local Spring = require(Shared:WaitForChild("Util"):WaitForChild("Spring"))

local ProfileStore = require(script.Parent.Parent.ProfileStore)
local Widgets = require(script.Parent.Widgets)
local Format = require(script.Parent.Format)
local Api = require(script.Parent.Flight.Api)
local Dock = require(script.Parent.Flight.Dock)
local Draw = require(script.Parent.Flight.Draw)
local FrameData = require(script.Parent.Flight.FrameData)
local Status = require(script.Parent.Flight.Status)

export type Module = { Update: (dt: number) -> (), Destroy: () -> () }

local Hud = {}

local UPDATE_INTERVAL = 1 / 20 -- text and bars; plenty for readouts
local BAR_HEIGHT = 28

-- Vertical tick on a Widgets bar's track at `fraction` (threshold markers).
local function marker(bar: Widgets.Bar, fraction: number, color: Color3): Frame?
	local track = bar.Frame:FindFirstChild("Track")
	if not track then
		return nil
	end
	return Draw.Rect({
		Name = "Marker",
		Parent = track,
		Size = UDim2.new(0, 2, 1, 4),
		Position = UDim2.new(math.clamp(fraction, 0, 1), -1, 0, -2),
		Color = color,
		ZIndex = 3,
	})
end

local function smoothstep(x: number): number
	local t = math.clamp(x, 0, 1)
	return t * t * (3 - 2 * t)
end

function Hud.new(controllers: any, screen: ScreenGui?): Module
	local maid = Maid.new()
	local gui: ScreenGui
	if screen then
		gui = screen
	else
		gui = Widgets.Screen("WalkerHud", 6)
		maid:Add(gui)
	end

	--------------------------------------------------------------------------
	-- Top centre: status strip
	--------------------------------------------------------------------------
	local statusDock = maid:Add(Dock.new({
		Name = "HudStatus",
		Parent = gui,
		Anchor = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, Dock.Margin),
		Size = Vector2.new(440, Dock.StatusHeight),
	}))
	local statusPanel = Widgets.Panel({ Name = "Status", Size = UDim2.fromScale(1, 1), Parent = statusDock, Alt = true })
	local stateLabel = Widgets.Label({
		Name = "State",
		Parent = statusPanel.Content,
		Font = Theme.Fonts.Title,
		TextSize = 17,
		XAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 20),
	})
	local infoLabel = Widgets.Label({
		Name = "Info",
		Parent = statusPanel.Content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		XAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 13),
		Position = UDim2.fromOffset(0, 20),
	})
	local persistLabel = Widgets.Label({
		Name = "Persistence",
		Parent = statusPanel.Content,
		TextSize = Theme.TextSize.Small - 1,
		Color = Theme.Colors.Danger,
		XAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 13),
		Position = UDim2.fromOffset(0, 33),
	})

	--------------------------------------------------------------------------
	-- Bottom left: engine
	--------------------------------------------------------------------------
	local engineDock = maid:Add(Dock.new({
		Name = "HudEngine",
		Parent = gui,
		Anchor = Vector2.new(0, 1),
		Position = UDim2.new(0, Dock.Margin, 1, -Dock.Margin),
		Size = Vector2.new(Dock.SidePanelWidth, 206),
		PadBottom = Dock.AboveControls,
	}))
	local enginePanel = Widgets.Panel({ Name = "Engine", Size = UDim2.fromScale(1, 1), Parent = engineDock, Title = "ENGINE // POWER" })
	Widgets.List(enginePanel.Content, 4)
	local engineLamp = Widgets.Lamp(enginePanel.Content, "ENGINE", 1)
	local tempBar = Widgets.Bar({ Name = "Temp", Label = "TEMPERATURE", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 2, Parent = enginePanel.Content })
	marker(tempBar, Status.TempFraction(Config.Engine.WarningTemp), Theme.Colors.Warning)
	marker(tempBar, Status.TempFraction(Config.Engine.OverheatTemp), Theme.Colors.Danger)
	local powerBar = Widgets.Bar({ Name = "Power", Label = "POWER OUTPUT", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 3, Parent = enginePanel.Content, Color = Theme.Colors.Secondary })
	local loadBar = Widgets.Bar({ Name = "Load", Label = "ENGINE LOAD", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 4, Parent = enginePanel.Content })
	local integrityBar = Widgets.Bar({ Name = "Integrity", Label = "HULL INTEGRITY", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 5, Parent = enginePanel.Content })
	local engineInfo = Widgets.Label({
		Name = "EngineInfo",
		Parent = enginePanel.Content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		Size = UDim2.new(1, 0, 0, 14),
		LayoutOrder = 6,
	})

	--------------------------------------------------------------------------
	-- Bottom right: weapon, shield, scan
	--------------------------------------------------------------------------
	local combatDock = maid:Add(Dock.new({
		Name = "HudCombat",
		Parent = gui,
		Anchor = Vector2.new(1, 1),
		Position = UDim2.new(1, -Dock.Margin, 1, -Dock.Margin),
		Size = Vector2.new(Dock.SidePanelWidth, 206),
		PadBottom = Dock.AboveControls,
	}))
	local combatPanel = Widgets.Panel({ Name = "Combat", Size = UDim2.fromScale(1, 1), Parent = combatDock, Title = "WEAPON // SHIELD" })
	Widgets.List(combatPanel.Content, 4)
	local weaponLamp = Widgets.Lamp(combatPanel.Content, "WEAPON", 1)
	local heatBar = Widgets.Bar({ Name = "Heat", Label = "BLASTER HEAT", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 2, Parent = combatPanel.Content })
	marker(heatBar, Config.Weapon.OverheatRecover / Config.Weapon.OverheatThreshold, Theme.Colors.Secondary)
	local shieldLamp = Widgets.Lamp(combatPanel.Content, "SHIELD", 3)
	local shieldBar = Widgets.Bar({ Name = "ShieldEnergy", Label = "SHIELD ENERGY", Size = UDim2.new(1, 0, 0, BAR_HEIGHT), LayoutOrder = 4, Parent = combatPanel.Content, Color = Theme.Colors.Shield })
	marker(shieldBar, Config.Shield.MinActivateEnergy / Config.Shield.MaxEnergy, Theme.Colors.Warning)
	local capacityMarker = marker(shieldBar, 1, Theme.Colors.Danger)
	local shieldInfo = Widgets.Label({
		Name = "ShieldInfo",
		Parent = combatPanel.Content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		Size = UDim2.new(1, 0, 0, 14),
		LayoutOrder = 5,
	})
	local scanLamp = Widgets.Lamp(combatPanel.Content, "SCAN", 6)

	--------------------------------------------------------------------------
	-- Bottom centre: motion
	--------------------------------------------------------------------------
	local motionDock = maid:Add(Dock.new({
		Name = "HudMotion",
		Parent = gui,
		Anchor = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -Dock.Margin),
		Size = Vector2.new(390, 92),
		PadBottom = Dock.AboveControls,
	}))
	local motionPanel = Widgets.Panel({ Name = "Motion", Size = UDim2.fromScale(1, 1), Parent = motionDock })
	local content = motionPanel.Content

	local speedLabel = Widgets.Label({
		Name = "Speed",
		Parent = content,
		Font = Theme.Fonts.Bold,
		TextSize = 30,
		XAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.fromOffset(96, 34),
	})
	Widgets.Label({
		Name = "SpeedUnit",
		Parent = content,
		Text = "ST/S",
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		XAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.fromOffset(96, 14),
		Position = UDim2.fromOffset(0, 34),
	})
	local limitLabel = Widgets.Label({
		Name = "Limit",
		Parent = content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		XAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.fromOffset(96, 14),
		Position = UDim2.fromOffset(0, 50),
	})

	-- Gait selector: three cells with a sliding indicator that blends over
	-- Config.Movement.ModeBlendTime exactly like the gait animation does.
	local modeStrip = Draw.Group("Modes", content, UDim2.fromOffset(140, 22), UDim2.fromOffset(108, 0))
	local modeCells: { TextLabel } = {}
	local modeCount = #Config.Movement.ModeOrder
	for i, mode in Config.Movement.ModeOrder do
		local cell = Widgets.Label({
			Name = mode,
			Parent = modeStrip,
			Text = Format.ModeShort(mode),
			Font = Theme.Fonts.Bold,
			TextSize = Theme.TextSize.Small,
			Color = Theme.Colors.TextDim,
			XAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.new(1 / modeCount, 0, 0, 18),
			Position = UDim2.fromScale((i - 1) / modeCount, 0),
		})
		modeCells[i] = cell
	end
	local modeIndicator = Draw.Rect({
		Name = "Indicator",
		Parent = modeStrip,
		Size = UDim2.new(1 / modeCount, 0, 0, 3),
		Position = UDim2.new(0, 0, 0, 19),
		Color = Theme.Colors.Primary,
	})
	local speedBar = Widgets.Bar({ Name = "SpeedBar", Size = UDim2.fromOffset(140, 10), Position = UDim2.fromOffset(108, 28), Parent = content, ShowValue = false })
	local blendLabel = Widgets.Label({
		Name = "Blend",
		Parent = content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		XAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.fromOffset(140, 14),
		Position = UDim2.fromOffset(108, 44),
	})

	local crouchLamp = Widgets.Lamp(content, "STANDING", 0)
	crouchLamp.Frame.Size = UDim2.fromOffset(118, 18)
	crouchLamp.Frame.Position = UDim2.fromOffset(260, 0)
	local jumpLabel = Widgets.Label({
		Name = "Jump",
		Parent = content,
		Font = Theme.Fonts.Bold,
		TextSize = Theme.TextSize.Small,
		Size = UDim2.fromOffset(118, 14),
		Position = UDim2.fromOffset(260, 20),
	})
	local jumpBar = Widgets.Bar({ Name = "JumpCharge", Size = UDim2.fromOffset(118, 8), Position = UDim2.fromOffset(260, 37), Parent = content, ShowValue = false })
	local airLabel = Widgets.Label({
		Name = "Ground",
		Parent = content,
		TextSize = Theme.TextSize.Small,
		Color = Theme.Colors.TextDim,
		Size = UDim2.fromOffset(118, 14),
		Position = UDim2.fromOffset(260, 50),
	})

	local docks = { statusDock, engineDock, combatDock, motionDock }

	--------------------------------------------------------------------------
	-- Update
	--------------------------------------------------------------------------
	local accumulator = UPDATE_INTERVAL
	local displaySpeed = 0
	local modeTarget = 0
	local modeFrom = 1
	local blendPos = 1
	local blendStart = -math.huge
	local visible = true

	local function setVisible(on: boolean)
		if on ~= visible then
			visible = on
			for _, dock in docks do
				dock.Visible = on
			end
		end
	end

	local function update(dt: number)
		accumulator += dt
		if accumulator < UPDATE_INTERVAL then
			return
		end
		local step = accumulator
		accumulator = 0

		local s = FrameData.Snapshot()
		if s == nil then
			setVisible(false)
			return
		end
		setVisible(true)
		local now = FrameData.Now()
		local effects = FrameData.Effects()
		local blink = (os.clock() * 3) % 1 < 0.5

		-- Status strip
		local stateTone = Status.StateTone(s.State)
		stateLabel.Text = Format.StateLabel(s.State)
		stateLabel.TextColor3 = if stateTone == "Danger" and not blink then Theme.Colors.Text else Status.ToneColor(stateTone)
		local parts = {}
		local stage = Format.SequenceLabel(s.Power, s.SequenceStage)
		if stage ~= "" then
			table.insert(parts, stage)
		end
		table.insert(parts, "OP MODE " .. Format.OpModeLabel(s.OpMode))
		if now < s.ScanUntil then
			table.insert(parts, "SCAN " .. Format.Seconds(s.ScanUntil - now))
		end
		if s.Repairing ~= "" then
			table.insert(parts, "REPAIRING " .. Format.ComponentLabel(s.Repairing))
		end
		infoLabel.Text = table.concat(parts, "  //  ")
		local profile = ProfileStore.Get()
		local persistence = if profile then profile.Persistence else "Loading"
		if persistence == "Offline" then
			persistLabel.Text = "PROFILE OFFLINE - PROGRESS IS NOT BEING SAVED"
			persistLabel.TextColor3 = Theme.Colors.Danger
		elseif persistence == "Loading" then
			persistLabel.Text = "PILOT PROFILE LOADING"
			persistLabel.TextColor3 = Theme.Colors.TextDim
		else
			persistLabel.Text = ""
		end

		-- Engine
		local engineText, engineTone = Status.Engine(s, now)
		engineLamp:Set(Status.ToneColor(engineTone), "ENGINE " .. engineText)
		tempBar:SetValue(Status.TempFraction(s.EngineTemp), Format.Temp(s.EngineTemp))
		tempBar:SetColor(Status.ToneColor(Status.TempTone(s.EngineTemp)))
		powerBar:SetValue(s.EnginePower)
		loadBar:SetValue(s.EngineLoad)
		loadBar:SetColor(if s.EngineLoad >= 0.9 then Theme.Colors.Warning else Theme.Colors.Primary)
		integrityBar:SetValue(s.Integrity)
		integrityBar:SetColor(Theme.ConditionColor(s.Integrity))
		local performance = if effects then effects.EnginePerformance else 1
		engineInfo.Text = string.format(
			"CONDITION %s  //  OUTPUT CAP %s",
			Format.Percent(Status.Fraction(s, "Engine")),
			Format.Percent(performance)
		)

		-- Weapon
		local weaponText, weaponTone = Status.Weapon(s, now)
		weaponLamp:Set(Status.ToneColor(weaponTone), "WEAPON " .. weaponText)
		local heatText: string
		if now < s.WeaponJammedUntil then
			heatText = "JAMMED " .. Format.Seconds(s.WeaponJammedUntil - now)
		elseif s.Overheated then
			heatText = "OVERHEATED"
		else
			heatText = Format.Percent(s.Heat)
		end
		heatBar:SetValue(s.Heat, heatText)
		if s.Overheated or now < s.WeaponJammedUntil then
			heatBar:SetColor(if blink then Theme.Colors.Danger else Theme.Colors.Heat)
		else
			heatBar:SetColor(Theme.HeatColor(s.Heat))
		end

		-- Shield
		local shieldText, shieldTone = Status.Shield(s, now)
		shieldLamp:Set(if shieldTone == "Danger" and not blink then Theme.Colors.Disabled else Status.ToneColor(shieldTone), "SHIELD " .. shieldText)
		local nominal = Config.Shield.MaxEnergy
		shieldBar:SetValue(s.ShieldEnergy / nominal, string.format("%d/%d", math.floor(s.ShieldEnergy + 0.5), math.floor(s.ShieldMax + 0.5)))
		if shieldText == "FAILED" then
			shieldBar:SetColor(Theme.Colors.Disabled)
		elseif s.ShieldActive then
			shieldBar:SetColor(Theme.Colors.Shield)
		elseif s.ShieldEnergy < Config.Shield.MinActivateEnergy then
			shieldBar:SetColor(Theme.Colors.Warning)
		else
			shieldBar:SetColor(Theme.Colors.Primary)
		end
		local capacity = math.clamp(s.ShieldMax / nominal, 0, 1)
		if capacityMarker then
			capacityMarker.Visible = capacity < 0.995
			capacityMarker.Position = UDim2.new(capacity, -1, 0, -2)
		end
		shieldInfo.Text = string.format(
			"GENERATOR %s  //  CAPACITY %s",
			Format.Percent(Status.Fraction(s, "ShieldGenerator")),
			Format.Percent(capacity)
		)
		local scanText, scanTone = Status.Scan(s, now)
		scanLamp:Set(Status.ToneColor(scanTone), "SCAN " .. scanText)

		-- Motion
		local velocity = Api.Velocity(controllers, s.Model)
		local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
		displaySpeed = Spring.Approach(displaySpeed, speed, 12, step)
		speedLabel.Text = Format.Speed(displaySpeed)
		limitLabel.Text = "LIMIT " .. Format.Speed(s.SpeedLimit)
		local limit = math.max(s.SpeedLimit, 0.1)
		speedBar:SetValue(displaySpeed / limit)
		speedBar:SetColor(if displaySpeed > limit * 1.05 then Theme.Colors.Warning else Theme.Colors.Primary)

		local target = Status.ModeIndex(s.MoveMode)
		if target ~= modeTarget then
			modeFrom = if modeTarget == 0 then target else blendPos
			modeTarget = target
			blendStart = os.clock()
		end
		local blend = math.clamp((os.clock() - blendStart) / math.max(Config.Movement.ModeBlendTime, 1e-3), 0, 1)
		blendPos = modeFrom + (modeTarget - modeFrom) * smoothstep(blend)
		modeIndicator.Position = UDim2.new((blendPos - 1) / modeCount, 0, 0, 19)
		for i, cell in modeCells do
			cell.TextColor3 = if i == target then Theme.Colors.Primary else Theme.Colors.TextDim
		end
		blendLabel.Text = if blend < 1 then "GAIT BLEND " .. Format.Percent(blend) else "GAIT " .. Format.ModeLabel(s.MoveMode)

		crouchLamp:Set(if s.Crouch then Theme.Colors.Secondary else Theme.Colors.Disabled, if s.Crouch then "CROUCHED" else "STANDING")
		local jumpText, jumpReady = Status.Jump(s, now, effects)
		jumpLabel.Text = "JUMP " .. jumpText
		jumpLabel.TextColor3 = if jumpReady then Theme.Colors.Good else Theme.Colors.Warning
		jumpBar:SetValue(Status.JumpCharge(s, now))
		jumpBar:SetColor(if jumpReady then Theme.Colors.Good else Theme.Colors.Warning)
		local grounded = Api.Grounded(controllers)
		if grounded == nil then
			grounded = s.Motion ~= "AIRBORNE"
		end
		airLabel.Text = string.format("%s  //  JUMP PWR %s", if grounded then "GROUNDED" else "AIRBORNE", Format.Percent(s.JumpPower))
	end

	return {
		Update = update,
		Destroy = function()
			maid:Destroy()
		end,
	}
end

return Hud
