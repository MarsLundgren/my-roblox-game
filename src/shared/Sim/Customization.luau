--!strict
-- Customization presets and validation. Selections are palette indices and
-- names from fixed lists, so the server can validate them exactly and every
-- client renders the same result.

local Config = require(script.Parent.Parent.Config)

local Customization = {}

export type Selection = {
	Preset: string,
	Primary: number, -- index into Config.Customization.ArmorPalette
	Secondary: number,
	Accent: number,
	Light: number, -- index into Config.Customization.LightPalette
	Marking: string, -- one of Config.Customization.Markings
	Attachments: { string }, -- subset of Config.Customization.Attachments
}

-- Preset order as shown in the UI. "Custom" means "whatever the pilot picked".
Customization.PresetOrder = {
	"StandardMilitary",
	"Reconnaissance",
	"HeavyCombat",
	"Experimental",
	"Veteran",
	"Training",
	"Custom",
}

Customization.PresetLabels = {
	StandardMilitary = "STANDARD MILITARY",
	Reconnaissance = "RECONNAISSANCE",
	HeavyCombat = "HEAVY COMBAT",
	Experimental = "EXPERIMENTAL",
	Veteran = "VETERAN",
	Training = "TRAINING",
	Custom = "CUSTOM",
}

Customization.Presets = {
	StandardMilitary = { Primary = 2, Secondary = 4, Accent = 5, Light = 1, Marking = "UnitNumber", Attachments = {} },
	Reconnaissance = { Primary = 7, Secondary = 4, Accent = 8, Light = 2, Marking = "Chevrons", Attachments = { "SensorMast", "AntennaExtension" } },
	HeavyCombat = { Primary = 4, Secondary = 5, Accent = 13, Light = 4, Marking = "HazardStripes", Attachments = { "ArmorSkirts", "PowerCells" } },
	Experimental = { Primary = 18, Secondary = 12, Accent = 16, Light = 6, Marking = "UnitNumber", Attachments = { "SensorMast", "PowerCells" } },
	Veteran = { Primary = 9, Secondary = 10, Accent = 14, Light = 3, Marking = "ServiceTally", Attachments = { "SideLamps", "ArmorSkirts" } },
	Training = { Primary = 15, Secondary = 5, Accent = 14, Light = 3, Marking = "HazardStripes", Attachments = { "SideLamps" } },
}

function Customization.Default(): Selection
	return Customization.FromPreset("StandardMilitary")
end

function Customization.FromPreset(name: string): Selection
	local preset = (Customization.Presets :: any)[name] or Customization.Presets.StandardMilitary
	return {
		Preset = if (Customization.Presets :: any)[name] then name else "StandardMilitary",
		Primary = preset.Primary,
		Secondary = preset.Secondary,
		Accent = preset.Accent,
		Light = preset.Light,
		Marking = preset.Marking,
		Attachments = table.clone(preset.Attachments),
	}
end

local function isIndex(v: any, n: number): boolean
	return type(v) == "number" and v == v and v % 1 == 0 and v >= 1 and v <= n
end

local function contains(list: { string }, value: any): boolean
	for _, item in list do
		if item == value then
			return true
		end
	end
	return false
end

-- Validates an untrusted selection. Returns a clean copy or nil + reason.
function Customization.Validate(raw: any): (Selection?, string?)
	if type(raw) ~= "table" then
		return nil, "selection must be a table"
	end
	local c = Config.Customization
	local armor = #c.ArmorPalette
	if not (isIndex(raw.Primary, armor) and isIndex(raw.Secondary, armor) and isIndex(raw.Accent, armor)) then
		return nil, "invalid armour colour"
	end
	if not isIndex(raw.Light, #c.LightPalette) then
		return nil, "invalid light colour"
	end
	if not contains(c.Markings, raw.Marking) then
		return nil, "invalid marking"
	end
	if type(raw.Attachments) ~= "table" then
		return nil, "invalid attachments"
	end
	local attachments: { string } = {}
	local seen: { [string]: boolean } = {}
	local count = 0
	for _, name in raw.Attachments do
		count += 1
		if count > #c.Attachments then
			return nil, "too many attachments"
		end
		if not contains(c.Attachments, name) then
			return nil, "unknown attachment"
		end
		if not seen[name] then
			seen[name] = true
			table.insert(attachments, name)
		end
	end
	if #attachments > c.MaxAttachments then
		return nil, "too many attachments"
	end
	local preset = if contains(Customization.PresetOrder, raw.Preset) then raw.Preset else "Custom"
	return {
		Preset = preset,
		Primary = raw.Primary,
		Secondary = raw.Secondary,
		Accent = raw.Accent,
		Light = raw.Light,
		Marking = raw.Marking,
		Attachments = attachments,
	}, nil
end

function Customization.Colors(sel: Selection): { Primary: Color3, Secondary: Color3, Accent: Color3, Light: Color3 }
	local c = Config.Customization
	return {
		Primary = c.ArmorPalette[sel.Primary],
		Secondary = c.ArmorPalette[sel.Secondary],
		Accent = c.ArmorPalette[sel.Accent],
		Light = c.LightPalette[sel.Light],
	}
end

-- Compact serialisation for attributes / DataStore.
function Customization.Encode(sel: Selection): string
	return string.format(
		"%s|%d|%d|%d|%d|%s|%s",
		sel.Preset,
		sel.Primary,
		sel.Secondary,
		sel.Accent,
		sel.Light,
		sel.Marking,
		table.concat(sel.Attachments, ",")
	)
end

function Customization.Decode(text: any): Selection?
	if type(text) ~= "string" then
		return nil
	end
	local parts = string.split(text, "|")
	if #parts ~= 7 then
		return nil
	end
	local attachments = if parts[7] == "" then {} else string.split(parts[7], ",")
	local sel, _ = Customization.Validate({
		Preset = parts[1],
		Primary = tonumber(parts[2]),
		Secondary = tonumber(parts[3]),
		Accent = tonumber(parts[4]),
		Light = tonumber(parts[5]),
		Marking = parts[6],
		Attachments = attachments,
	})
	return sel
end

return Customization
