--!strict
-- Pilot settings (SPEC section 19). Settings are presentation preferences only
-- (camera, interface, audio, effects): they are sanitised against
-- Sim/SettingsSchema (known keys, types, ranges, steps) and stored in the
-- profile. No server rule ever reads them, so a client cannot use them to
-- loosen a gameplay restriction.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local SettingsSchema = require(Shared.Sim.SettingsSchema)
local ProfileSchema = require(script.Parent.Data.ProfileSchema)

local SettingsService = {}

local services: { [string]: any } = {}

-- The pilot's stored settings (complete and valid), or the defaults.
function SettingsService.Get(player: Player): { [string]: any }
	local persistence = services.Persistence
	local profile = if persistence then persistence.GetProfile(player) else nil
	if profile then
		return SettingsSchema.Sanitize(profile.Settings, nil)
	end
	return SettingsSchema.Defaults()
end

-- Request "SaveSettings" { Settings }. Unknown keys are dropped, invalid
-- values keep the previously stored value. Returns (ok, error?, data?) where
-- data is the settings as stored.
function SettingsService.HandleSave(player: Player, raw: any): (boolean, string?, any?)
	local persistence = services.Persistence
	local profile = if persistence then persistence.GetProfile(player) else nil
	if not profile then
		return false, "PROFILE LOADING", nil
	end
	local sanitized = SettingsSchema.Sanitize(raw, profile.Settings)
	persistence.Update(player, function(p: ProfileSchema.Profile)
		p.Settings = sanitized
	end)
	return true, nil, table.clone(sanitized)
end

function SettingsService.Init(registry: { [string]: any })
	services = registry
end

function SettingsService.Start() end

return SettingsService
