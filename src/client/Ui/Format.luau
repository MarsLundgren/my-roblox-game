--!strict
-- Pure text formatting helpers shared by every in-flight interface. No
-- instances, no services: everything here is unit tested (tests/ui.spec.luau).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))

local Format = {}

local function finite(value: number): number
	if value ~= value or value == math.huge or value == -math.huge then
		return 0
	end
	return value
end

-- 0..1 -> "87%". Values outside 0..1 are clamped; NaN reads as 0%.
function Format.Percent(fraction: number): string
	local f = math.clamp(finite(fraction), 0, 1)
	return string.format("%d%%", math.floor(f * 100 + 0.5))
end

-- Fixed decimals with NaN/inf protection.
function Format.Fixed(value: number, decimals: number): string
	return string.format("%." .. tostring(math.max(0, math.floor(decimals))) .. "f", finite(value))
end

-- Studs per second, one decimal.
function Format.Speed(studsPerSecond: number): string
	return string.format("%.1f", math.max(0, finite(studsPerSecond)))
end

-- Engine temperature in degrees Celsius.
function Format.Temp(celsius: number): string
	return string.format("%d°C", math.floor(finite(celsius) + 0.5))
end

-- Distance in studs: "245 ST", "1.2K ST".
function Format.Distance(studs: number): string
	local d = math.max(0, finite(studs))
	if d >= 1000 then
		return string.format("%.1fK ST", d / 1000)
	end
	return string.format("%d ST", math.floor(d + 0.5))
end

-- Short countdown: "1.4s" under ten seconds, "12s" above. Never negative.
function Format.Seconds(seconds: number): string
	local s = math.max(0, finite(seconds))
	if s < 10 then
		return string.format("%.1fs", s)
	end
	return string.format("%ds", math.ceil(s))
end

-- "MM:SS" (or "H:MM:SS" past an hour).
function Format.Clock(seconds: number): string
	local s = math.max(0, math.floor(finite(seconds)))
	local h = s // 3600
	local m = (s % 3600) // 60
	local sec = s % 60
	if h > 0 then
		return string.format("%d:%02d:%02d", h, m, sec)
	end
	return string.format("%02d:%02d", m, sec)
end

-- Compass heading "045" (0..359).
function Format.Heading(degrees: number): string
	local d = math.floor(finite(degrees) + 0.5) % 360
	return string.format("%03d", d)
end

local CARDINALS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }

-- 8-point cardinal direction for a heading in degrees.
function Format.Cardinal(degrees: number): string
	local d = finite(degrees) % 360
	local index = math.floor((d + 22.5) / 45) % 8
	return CARDINALS[index + 1]
end

-- Signed degrees "+12°" / "-4°".
function Format.SignedDegrees(degrees: number): string
	local d = math.floor(finite(degrees) + 0.5)
	if d > 0 then
		return string.format("+%d°", d)
	end
	return string.format("%d°", d)
end

-- "184/320"
function Format.Health(value: number, max: number): string
	return string.format("%d/%d", math.floor(math.max(0, finite(value)) + 0.5), math.floor(math.max(0, finite(max)) + 0.5))
end

-- Shortens text to `maxLength` characters (UTF-8 aware), ending in "..".
function Format.Trim(text: string, maxLength: number): string
	local length = utf8.len(text)
	if length == nil or length <= maxLength then
		return text
	end
	local cut = utf8.offset(text, math.max(1, maxLength - 1))
	if cut == nil then
		return text
	end
	return string.sub(text, 1, cut - 1) .. ".."
end

-- Display name for a state attribute value ("SHUTTING_DOWN" -> "SHUTTING DOWN").
function Format.StateLabel(state: string): string
	return (string.gsub(string.upper(state), "_", " "))
end

local MODE_LABELS: { [string]: string } = {
	Walk = "WALK",
	Standard = "STANDARD",
	Fast = "FAST",
}

local MODE_SHORT: { [string]: string } = {
	Walk = "WALK",
	Standard = "STD",
	Fast = "FAST",
}

function Format.ModeLabel(mode: string): string
	return MODE_LABELS[mode] or string.upper(mode)
end

function Format.ModeShort(mode: string): string
	return MODE_SHORT[mode] or string.upper(string.sub(mode, 1, 4))
end

function Format.OpModeLabel(mode: string): string
	if mode == "Recon" then
		return "RECONNAISSANCE"
	end
	return string.upper(mode)
end

function Format.ComponentLabel(component: string): string
	local labels = Config.Components.Labels :: { [string]: string }
	return labels[component] or string.upper(component)
end

-- Label of a startup/shutdown stage key for the current power state.
-- Startup is searched first unless the walker is shutting down; unknown keys
-- are shown as-is so a new server stage is never hidden.
function Format.SequenceLabel(power: string, stageKey: string): string
	if stageKey == "" then
		return ""
	end
	local first = if power == "SHUTTING_DOWN" then Config.Engine.ShutdownStages else Config.Engine.StartupStages
	local second = if power == "SHUTTING_DOWN" then Config.Engine.StartupStages else Config.Engine.ShutdownStages
	for _, stage in first do
		if stage.Key == stageKey then
			return stage.Label
		end
	end
	for _, stage in second do
		if stage.Key == stageKey then
			return stage.Label
		end
	end
	return string.upper(stageKey)
end

-- Index of a stage key in the sequence that applies to `power` (0 if none).
function Format.SequenceIndex(power: string, stageKey: string): number
	local stages = if power == "SHUTTING_DOWN" then Config.Engine.ShutdownStages else Config.Engine.StartupStages
	for i, stage in stages do
		if stage.Key == stageKey then
			return i
		end
	end
	return 0
end

-- Text for each TargetLock stage.
function Format.LockStage(stage: string, lockProgress: number): string
	if stage == "Detected" then
		return "TARGET DETECTED"
	elseif stage == "Acquiring" then
		return "ACQUIRING"
	elseif stage == "Locking" then
		return string.format("LOCKING %d%%", math.floor(math.clamp(finite(lockProgress), 0, 1) * 100))
	elseif stage == "Locked" then
		return "TARGET LOCKED"
	elseif stage == "Lost" then
		return "LOCK LOST"
	end
	return "NO TARGET"
end

local KEY_NAMES: { [string]: string } = {
	LeftShift = "SHIFT",
	RightShift = "SHIFT",
	LeftControl = "CTRL",
	RightControl = "CTRL",
	LeftAlt = "ALT",
	RightAlt = "ALT",
	Space = "SPACE",
	Tab = "TAB",
	Return = "ENTER",
	Backspace = "BKSP",
	MouseButton1 = "LMB",
	MouseButton2 = "RMB",
	MouseButton3 = "MMB",
	Zero = "0",
	One = "1",
	Two = "2",
	Three = "3",
	Four = "4",
	Five = "5",
	Six = "6",
	Seven = "7",
	Eight = "8",
	Nine = "9",
}

-- Short badge text for a key binding (KeyCode or UserInputType).
function Format.KeyName(key: EnumItem?): string
	if key == nil then
		return ""
	end
	local name = key.Name
	return KEY_NAMES[name] or string.upper(name)
end

return Format
