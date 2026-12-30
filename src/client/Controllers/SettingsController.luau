--!strict
-- Local pilot settings (docs/SPEC.md section 19). Values are always a complete,
-- sanitised SettingsSchema table: defaults first, then the settings stored in
-- the pilot's profile once the server sends it, then local edits. Edits are
-- applied immediately and saved through Net.Request("SaveSettings") after
-- Config.Settings.SaveDebounce seconds without further changes.
--
-- Settings only change presentation (camera, interface, audio, effects); the
-- server re-sanitises them and none of them can loosen a gameplay rule.
--
-- Consumers: CameraController (sensitivity, distance, height, smoothing,
-- cockpit preference, shake), AudioController (MasterVolume),
-- EffectsController (EffectsIntensity), this module (UIScale, UIOpacity via
-- Ui/Widgets). They read Get() and listen to Changed.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local SettingsSchema = require(Shared:WaitForChild("Sim"):WaitForChild("SettingsSchema"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))

local Client = script.Parent.Parent
local Net = require(Client:WaitForChild("Net"))
local ProfileStore = require(Client:WaitForChild("ProfileStore"))
local Widgets = require(Client:WaitForChild("Ui"):WaitForChild("Widgets"))

local SettingsController = {}

-- Fired with (key: string, value: any) after a setting changed.
SettingsController.Changed = Signal.new()

local MAX_SAVE_ATTEMPTS = 3

local values: { [string]: any } = SettingsSchema.Defaults()
local saveThread: thread? = nil
local saving = false
local dirty = false -- local edits not yet confirmed by the server
local started = false

local function apply(key: string)
	if key == "UIScale" then
		Widgets.SetScale(values.UIScale)
	elseif key == "UIOpacity" then
		Widgets.SetOpacity(values.UIOpacity)
	end
end

local function applyAll()
	for _, field in SettingsSchema.Fields do
		apply(field.Key)
	end
end

local function flush()
	saveThread = nil
	if saving then
		-- A save is in flight; schedule another pass once it completes.
		dirty = true
		return
	end
	saving = true
	local saved = false
	for attempt = 1, MAX_SAVE_ATTEMPTS do
		dirty = false
		local response = Net.Request("SaveSettings", { Settings = table.clone(values) })
		if response.Ok then
			saved = true
			break
		end
		warn(string.format("[Walker] settings save failed (%s), attempt %d of %d", tostring(response.Error), attempt, MAX_SAVE_ATTEMPTS))
		if attempt < MAX_SAVE_ATTEMPTS then
			task.wait(Config.Settings.SaveDebounce * attempt)
		end
	end
	saving = false
	if not saved then
		-- Give up until the next edit; the values stay applied locally.
		dirty = false
		return
	end
	if dirty and saveThread == nil then
		-- Edits arrived while the request was in flight: save those too.
		saveThread = task.delay(Config.Settings.SaveDebounce, flush)
	end
end

local function scheduleSave()
	dirty = true
	if saveThread then
		task.cancel(saveThread)
	end
	saveThread = task.delay(Config.Settings.SaveDebounce, flush)
end

-- Adopts settings from a server profile snapshot. Local edits that have not
-- been saved yet win (they are about to overwrite the stored copy anyway).
local function adopt(stored: { [string]: any }?)
	if dirty or saving or saveThread ~= nil then
		return
	end
	local sanitized = SettingsSchema.Sanitize(stored, values)
	for _, field in SettingsSchema.Fields do
		local key = field.Key
		if sanitized[key] ~= values[key] then
			values[key] = sanitized[key]
			apply(key)
			SettingsController.Changed:Fire(key, values[key])
		end
	end
end

function SettingsController.Init(_controllers: { [string]: any }) end

function SettingsController.Start()
	if started then
		return
	end
	started = true
	applyAll()
	ProfileStore.Changed:Connect(function(profile: any)
		if type(profile) == "table" then
			adopt(profile.Settings)
		end
	end)
	local profile = ProfileStore.Get()
	if profile then
		adopt(profile.Settings)
	end
end

-- Current value of a setting (nil for unknown keys).
function SettingsController.Get(key: string): any
	return values[key]
end

-- Copy of every setting (for the settings menu).
function SettingsController.All(): { [string]: any }
	return table.clone(values)
end

-- Sanitises, applies, signals and (debounced) saves a setting. Unknown keys
-- and invalid values are ignored.
function SettingsController.Set(key: string, value: any)
	if values[key] == nil then
		warn("[Walker] unknown setting " .. tostring(key))
		return
	end
	local raw = table.clone(values)
	raw[key] = value
	local sanitized = SettingsSchema.Sanitize(raw, values)
	local newValue = sanitized[key]
	if newValue == values[key] then
		return
	end
	values[key] = newValue
	apply(key)
	SettingsController.Changed:Fire(key, newValue)
	scheduleSave()
end

-- Restores every setting to its default (saved like any other edit).
function SettingsController.ResetDefaults()
	local defaults = SettingsSchema.Defaults()
	local changed = false
	for _, field in SettingsSchema.Fields do
		local key = field.Key
		if values[key] ~= defaults[key] then
			values[key] = defaults[key]
			apply(key)
			SettingsController.Changed:Fire(key, values[key])
			changed = true
		end
	end
	if changed then
		scheduleSave()
	end
end

return SettingsController
