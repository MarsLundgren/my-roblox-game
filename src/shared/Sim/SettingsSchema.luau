--!strict
-- Pilot settings schema. Settings only affect presentation (camera, UI,
-- audio, effects); none of them can loosen a server-controlled rule.

local SettingsSchema = {}

export type Kind = "number" | "boolean"
export type Field = { Key: string, Label: string, Kind: Kind, Default: any, Min: number?, Max: number?, Step: number? }

SettingsSchema.Fields = {
	{ Key = "MouseSensitivity", Label = "MOUSE SENSITIVITY", Kind = "number", Default = 1, Min = 0.1, Max = 3, Step = 0.05 },
	{ Key = "CameraDistance", Label = "CAMERA DISTANCE", Kind = "number", Default = 30, Min = 16, Max = 60, Step = 1 },
	{ Key = "CameraHeight", Label = "CAMERA HEIGHT", Kind = "number", Default = 7, Min = 1, Max = 16, Step = 0.5 },
	{ Key = "CameraSmoothing", Label = "CAMERA SMOOTHING", Kind = "number", Default = 0.55, Min = 0, Max = 0.95, Step = 0.05 },
	{ Key = "PreferCockpitCamera", Label = "START IN COCKPIT VIEW", Kind = "boolean", Default = false },
	{ Key = "UIScale", Label = "UI SCALE", Kind = "number", Default = 1, Min = 0.7, Max = 1.3, Step = 0.05 },
	{ Key = "UIOpacity", Label = "UI OPACITY", Kind = "number", Default = 0.85, Min = 0.3, Max = 1, Step = 0.05 },
	{ Key = "MasterVolume", Label = "SOUND VOLUME", Kind = "number", Default = 0.8, Min = 0, Max = 1, Step = 0.05 },
	{ Key = "EffectsIntensity", Label = "VISUAL EFFECTS", Kind = "number", Default = 1, Min = 0, Max = 1, Step = 0.05 },
	{ Key = "CameraShake", Label = "CAMERA SHAKE", Kind = "number", Default = 0.8, Min = 0, Max = 1, Step = 0.05 },
} :: { Field }

function SettingsSchema.Defaults(): { [string]: any }
	local out = {}
	for _, field in SettingsSchema.Fields do
		out[field.Key] = field.Default
	end
	return out
end

local function snap(value: number, field: Field): number
	local v = math.clamp(value, field.Min :: number, field.Max :: number)
	if field.Step and field.Step > 0 then
		v = math.floor(v / field.Step + 0.5) * field.Step
		v = math.clamp(v, field.Min :: number, field.Max :: number)
	end
	-- Trim float noise so stored values stay readable.
	return math.floor(v * 1000 + 0.5) / 1000
end

-- Returns a complete, valid settings table from untrusted input. Unknown keys
-- are dropped, invalid values fall back to the previous value or the default.
function SettingsSchema.Sanitize(raw: any, previous: { [string]: any }?): { [string]: any }
	local out = SettingsSchema.Defaults()
	if previous then
		for k, v in previous do
			if out[k] ~= nil and typeof(v) == typeof(out[k]) then
				out[k] = v
			end
		end
	end
	if type(raw) ~= "table" then
		return out
	end
	for _, field in SettingsSchema.Fields do
		local value = raw[field.Key]
		if field.Kind == "number" then
			if type(value) == "number" and value == value and math.abs(value) ~= math.huge then
				out[field.Key] = snap(value, field)
			end
		elseif field.Kind == "boolean" then
			if type(value) == "boolean" then
				out[field.Key] = value
			end
		end
	end
	return out
end

return SettingsSchema
