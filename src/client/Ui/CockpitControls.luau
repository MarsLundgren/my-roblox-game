--!strict
-- Cockpit button bar along the bottom of the flight HUD. One button per pilot
-- action (Status.ButtonOrder); each press fires the same InputController
-- action as its key, so buttons and keys share one code path and the server
-- validates both. Labels, enabled state, latched state and the reason a
-- button is unavailable come from Status.ButtonRules for the current walker
-- state. Click them with the free cursor (Cursor key) or in the menu.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Maid = require(Shared:WaitForChild("Util"):WaitForChild("Maid"))

local Widgets = require(script.Parent:WaitForChild("Widgets"))
local Format = require(script.Parent:WaitForChild("Format"))
local Api = require(script.Parent:WaitForChild("Flight"):WaitForChild("Api"))
local FrameData = require(script.Parent.Flight:WaitForChild("FrameData"))
local Status = require(script.Parent.Flight:WaitForChild("Status"))

local CockpitControls = {}

export type Module = { Update: (dt: number) -> (), Destroy: () -> () }

local UPDATE_INTERVAL = 1 / 10

function CockpitControls.new(controllers: any): Module
	local maid = Maid.new()
	local gui = Widgets.Screen("WalkerCockpitControls", 7)
	maid:Add(gui)
	local bar = Instance.new("Frame")
	bar.Name = "Buttons"
	bar.BackgroundTransparency = 1
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.new(0.5, 0, 1, -6)
	bar.Size = UDim2.fromOffset(#Status.ButtonOrder * 98, 34)
	bar.Parent = gui
	local layout = Widgets.List(bar, 4, true)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	local hint = Widgets.Label({
		Name = "Hint",
		Text = "",
		Parent = gui,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -44),
		Size = UDim2.fromOffset(520, 20),
		TextSize = 13,
		XAlignment = Enum.TextXAlignment.Center,
	})

	local buttons: { [string]: Widgets.Button } = {}
	local rules: { [string]: Status.ButtonRule } = {}
	for i, action in Status.ButtonOrder do
		local key = (Config.Controls :: any)[action]
		local b = Widgets.Button({
			Name = action,
			Text = action,
			Parent = bar,
			Size = UDim2.fromOffset(94, 32),
			LayoutOrder = i,
			TextSize = 11,
			Hotkey = if key then Format.KeyName(key) else nil,
			Toggle = true,
		})
		b.Activated:Connect(function()
			local rule = rules[action]
			if rule and rule.Enabled then
				Api.Trigger(controllers, action)
			end
		end)
		b.Instance.MouseEnter:Connect(function()
			local rule = rules[action]
			if rule then
				hint.Text = if rule.Enabled then rule.Hint else (rule.Reason or "UNAVAILABLE")
			end
		end)
		b.Instance.MouseLeave:Connect(function()
			hint.Text = ""
		end)
		buttons[action] = b
		maid:Add(function()
			b:Destroy()
		end)
	end

	local accumulator = UPDATE_INTERVAL
	local module: Module = {
		Update = function(dt: number)
			accumulator += dt
			if accumulator < UPDATE_INTERVAL then
				return
			end
			accumulator = 0
			local snapshot = FrameData.Snapshot()
			if not snapshot then
				return
			end
			local menu = controllers.MenuController
			local menuOpen = menu ~= nil and menu.IsOpen()
			rules = Status.ButtonRules(snapshot, FrameData.Now(), {
				CameraMode = Api.CameraMode(controllers),
				MenuOpen = menuOpen,
				DiagnosticsOpen = menuOpen,
			}, FrameData.Effects())
			for action, b in buttons do
				local rule = rules[action]
				if rule then
					b:SetText(rule.Label)
					b:SetEnabled(rule.Enabled, rule.Reason)
					b:SetActive(rule.Active)
				end
			end
			bar.Visible = not menuOpen
		end,
		Destroy = function()
			maid:Destroy()
		end,
	}
	return module
end

return CockpitControls
