--!strict
-- Pilot input (docs/ARCHITECTURE.md section 5).
--
-- While the local player pilots a walker, every Config.Controls key is bound
-- through ContextActionService above the default priorities and SUNK, so the
-- character / default player scripts never react to Space, Shift, WASD, C, E,
-- F, Q, V, X, Tab, G, M or B. The pilot humanoid's Jumping state is disabled so
-- Space (or a touch jump) can never throw the pilot out of the seat. All of
-- this is restored when piloting ends.
--
-- Discrete keys become `Action` signals (routed per the architecture's Action
-- routing table); held controls are read through `Intent()`. UI buttons call
-- `Trigger(name)` so a button and its hotkey always do the same thing.
-- Menu and Diagnostics stay bound on foot too, so the deployment / settings
-- menus are reachable before a walker exists.

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))
local Maid = require(Shared:WaitForChild("Util"):WaitForChild("Maid"))

local Client = script.Parent.Parent
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local DriveMath = require(script.Parent:WaitForChild("Pilot"):WaitForChild("DriveMath"))

local InputController = {}

export type Intent = { Throttle: number, Turn: number, FireHeld: boolean, LockHeld: boolean }

-- Fired with (name: string) for "Jump","Crouch","CycleMode","Shield","Camera","Engine",
-- "Exit","Scan","Diagnostics","Menu","SwitchTarget","Cursor".
InputController.Action = Signal.new()
-- Fired with (cursorFree: boolean) whenever CursorMode() changes.
InputController.CursorChanged = Signal.new()

local ACTION_NAMES = {
	"Jump",
	"Crouch",
	"CycleMode",
	"Shield",
	"Camera",
	"Engine",
	"Exit",
	"Scan",
	"Diagnostics",
	"Menu",
	"SwitchTarget",
	"Cursor",
}
local IS_ACTION: { [string]: boolean } = {}
for _, name in ACTION_NAMES do
	IS_ACTION[name] = true
end

-- Actions that stay bound while on foot (menus must be reachable to deploy).
local ALWAYS_BOUND: { [string]: boolean } = { Menu = true, Diagnostics = true }

-- Gamepad layout for the discrete actions (Cursor has none: gamepads use UI selection).
local GAMEPAD: { [string]: { Enum.KeyCode } } = {
	Jump = { Enum.KeyCode.ButtonA },
	Crouch = { Enum.KeyCode.ButtonB },
	Shield = { Enum.KeyCode.ButtonX },
	Camera = { Enum.KeyCode.ButtonY },
	CycleMode = { Enum.KeyCode.ButtonL3 },
	SwitchTarget = { Enum.KeyCode.ButtonR1 },
	Scan = { Enum.KeyCode.ButtonL1 },
	Engine = { Enum.KeyCode.DPadUp },
	Exit = { Enum.KeyCode.DPadDown },
	Diagnostics = { Enum.KeyCode.DPadRight },
	Menu = { Enum.KeyCode.ButtonSelect },
}

local STICK_DEADZONE = 0.18
local PRIORITY = Enum.ContextActionPriority.High.Value + 10
local BIND_PREFIX = "WalkerPilot_"

local held = {
	Forward = false,
	Backward = false,
	TurnLeft = false,
	TurnRight = false,
	MouseFire = false,
	PadFire = false,
	MouseLock = false,
	PadLock = false,
}
local stick = Vector2.zero
local piloting = false
local cursorToggled = false
local overrides: { [string]: boolean } = {}
local lastCursorMode = true
local pilotMaid = Maid.new()
local playerListWasEnabled: boolean? = nil
local started = false

local function keyFor(name: string): Enum.KeyCode | Enum.UserInputType
	return (Config.Controls :: any)[name]
end

local function releaseAll()
	for key in held :: any do
		(held :: any)[key] = false
	end
	stick = Vector2.zero
end

local function computeCursorMode(): boolean
	if not piloting then
		return true
	end
	return cursorToggled or next(overrides) ~= nil
end

local function refreshCursor()
	local mode = computeCursorMode()
	if mode ~= lastCursorMode then
		lastCursorMode = mode
		InputController.CursorChanged:Fire(mode)
	end
end

local function dispatch(name: string)
	if name == "Cursor" then
		if piloting then
			cursorToggled = not cursorToggled
			refreshCursor()
		end
	end
	InputController.Action:Fire(name)
end

local function onDiscrete(actionName: string, state: Enum.UserInputState, _input: InputObject): Enum.ContextActionResult
	if state == Enum.UserInputState.Begin then
		dispatch(string.sub(actionName, #BIND_PREFIX + 1))
	end
	return Enum.ContextActionResult.Sink
end

local function isDown(state: Enum.UserInputState): boolean
	return state == Enum.UserInputState.Begin or state == Enum.UserInputState.Change
end

local function onMove(_actionName: string, state: Enum.UserInputState, input: InputObject): Enum.ContextActionResult
	local down = isDown(state)
	local key = input.KeyCode
	if key == Enum.KeyCode.Thumbstick1 then
		stick = if down then Vector2.new(input.Position.X, input.Position.Y) else Vector2.zero
	elseif key == Config.Controls.Forward then
		held.Forward = down
	elseif key == Config.Controls.Backward then
		held.Backward = down
	elseif key == Config.Controls.TurnLeft then
		held.TurnLeft = down
	elseif key == Config.Controls.TurnRight then
		held.TurnRight = down
	end
	return Enum.ContextActionResult.Sink
end

local function onFire(_actionName: string, state: Enum.UserInputState, input: InputObject): Enum.ContextActionResult
	local down = state == Enum.UserInputState.Begin or (state == Enum.UserInputState.Change and input.Position.Z > 0.2)
	if input.KeyCode == Enum.KeyCode.ButtonR2 then
		held.PadFire = down
	else
		held.MouseFire = down
	end
	return Enum.ContextActionResult.Sink
end

local function onLock(_actionName: string, state: Enum.UserInputState, input: InputObject): Enum.ContextActionResult
	local down = state == Enum.UserInputState.Begin or (state == Enum.UserInputState.Change and input.Position.Z > 0.2)
	if input.KeyCode == Enum.KeyCode.ButtonL2 then
		held.PadLock = down
	else
		held.MouseLock = down
	end
	return Enum.ContextActionResult.Sink
end

local function bindDiscrete(name: string)
	local inputs: { any } = { keyFor(name) }
	for _, code in GAMEPAD[name] or {} do
		table.insert(inputs, code)
	end
	ContextActionService:BindActionAtPriority(BIND_PREFIX .. name, onDiscrete, false, PRIORITY, table.unpack(inputs))
end

local function bindPilotActions()
	for _, name in ACTION_NAMES do
		if not ALWAYS_BOUND[name] then
			bindDiscrete(name)
		end
	end
	ContextActionService:BindActionAtPriority(
		BIND_PREFIX .. "Move",
		onMove,
		false,
		PRIORITY,
		Config.Controls.Forward,
		Config.Controls.Backward,
		Config.Controls.TurnLeft,
		Config.Controls.TurnRight,
		Enum.KeyCode.Thumbstick1
	)
	ContextActionService:BindActionAtPriority(BIND_PREFIX .. "Fire", onFire, false, PRIORITY, Config.Controls.Fire, Enum.KeyCode.ButtonR2)
	ContextActionService:BindActionAtPriority(BIND_PREFIX .. "Lock", onLock, false, PRIORITY, Config.Controls.Lock, Enum.KeyCode.ButtonL2)
end

local function unbindPilotActions()
	for _, name in ACTION_NAMES do
		if not ALWAYS_BOUND[name] then
			ContextActionService:UnbindAction(BIND_PREFIX .. name)
		end
	end
	ContextActionService:UnbindAction(BIND_PREFIX .. "Move")
	ContextActionService:UnbindAction(BIND_PREFIX .. "Fire")
	ContextActionService:UnbindAction(BIND_PREFIX .. "Lock")
	releaseAll()
end

-- The seated pilot must never jump out of the seat: disable the Jumping state
-- on whichever humanoid the pilot currently has.
local function lockHumanoid(character: Model?)
	if not character then
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
	if humanoid and humanoid:IsA("Humanoid") and piloting then
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
		humanoid.Jump = false
	end
end

local function unlockHumanoid(character: Model?)
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
	end
end

-- Tab is the target-switch key; the core player list would otherwise toggle too.
local function setPlayerList(enabled: boolean)
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, enabled)
	end)
end

local function startPiloting()
	if piloting then
		return
	end
	piloting = true
	cursorToggled = false
	releaseAll()
	bindPilotActions()

	local player = Players.LocalPlayer
	task.spawn(lockHumanoid, player.Character)
	pilotMaid:Add(player.CharacterAdded:Connect(function(character)
		task.spawn(lockHumanoid, character)
	end))

	local ok, enabled = pcall(function()
		return StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.PlayerList)
	end)
	playerListWasEnabled = if ok then enabled else nil
	if playerListWasEnabled then
		setPlayerList(false)
	end
	refreshCursor()
end

local function stopPiloting()
	if not piloting then
		return
	end
	piloting = false
	pilotMaid:Destroy()
	unbindPilotActions()
	unlockHumanoid(Players.LocalPlayer.Character)
	if playerListWasEnabled then
		setPlayerList(true)
	end
	playerListWasEnabled = nil
	cursorToggled = false
	refreshCursor()
end

function InputController.Init(_controllers: { [string]: any }) end

function InputController.Start()
	if started then
		return
	end
	started = true
	-- Menus are reachable on foot as well as in the cockpit.
	for name in ALWAYS_BOUND do
		bindDiscrete(name)
	end
	WalkerWatcher.PilotChanged:Connect(function(model: Model?)
		if model then
			startPiloting()
		else
			stopPiloting()
		end
	end)
	if WalkerWatcher.Piloted() then
		startPiloting()
	end
	-- Lost key-up events would leave controls stuck: release everything when
	-- focus moves to a text box, another window or the Roblox menu.
	UserInputService.TextBoxFocused:Connect(releaseAll)
	UserInputService.WindowFocusReleased:Connect(releaseAll)
	GuiService.MenuOpened:Connect(releaseAll)
end

-- Current held controls. Throttle / Turn are -1..1 (Turn > 0 = turn right).
-- All zero / false while not piloting.
function InputController.Intent(): Intent
	if not piloting then
		return { Throttle = 0, Turn = 0, FireHeld = false, LockHeld = false }
	end
	local throttle = (if held.Forward then 1 else 0) - (if held.Backward then 1 else 0)
	local turn = (if held.TurnRight then 1 else 0) - (if held.TurnLeft then 1 else 0)
	throttle += DriveMath.Deadzone(stick.Y, STICK_DEADZONE)
	turn += DriveMath.Deadzone(stick.X, STICK_DEADZONE)
	return {
		Throttle = math.clamp(throttle, -1, 1),
		Turn = math.clamp(turn, -1, 1),
		FireHeld = held.MouseFire or held.PadFire,
		LockHeld = held.MouseLock or held.PadLock,
	}
end

-- True while the mouse cursor is free (always true when not piloting).
function InputController.CursorMode(): boolean
	return computeCursorMode()
end

-- Forces a free cursor while any override is on (menus, dialogs ...).
function InputController.SetCursorOverride(reason: string, on: boolean)
	overrides[reason] = if on then true else nil
	refreshCursor()
end

-- Fires an action exactly as if its key had been pressed (UI buttons).
function InputController.Trigger(name: string)
	if not IS_ACTION[name] then
		warn("[Walker] unknown input action " .. tostring(name))
		return
	end
	dispatch(name)
end

-- True while the local player pilots a walker (bindings active).
function InputController.Piloting(): boolean
	return piloting
end

return InputController
