--!strict
-- Playback catalogue for the generated sound library (tools/audio). Asset ids
-- come from SoundIds (written by tools/audio/upload.py); a sound whose id is
-- missing is simply not created, so an un-uploaded library is silent rather
-- than playing a wrong or placeholder asset.

local SoundIds = require(script.Parent:WaitForChild("SoundIds"))
local SoundManifest = require(script.Parent:WaitForChild("SoundManifest"))

local SoundLibrary = {}

-- Base volume per manifest group (the player's MasterVolume multiplies these).
SoundLibrary.GroupVolume = {
	Engine = 0.55,
	Movement = 0.8,
	Combat = 0.75,
	Damage = 0.75,
	Cockpit = 0.5,
} :: { [string]: number }

-- Groups heard only by the pilot (cockpit interface) rather than in the world.
SoundLibrary.LocalGroups = { Cockpit = true } :: { [string]: boolean }

-- Per-sound volume trims on top of the group volume.
local TRIM: { [string]: number } = {
	ServoWhir = 0.45,
	HydraulicHiss = 0.7,
	ShieldLoop = 0.5,
	LockAcquiring = 0.6,
	SparksLoop = 0.6,
	UiHover = 0.5,
	ExplosionLarge = 1.25,
	LandingHeavy = 1.1,
}

-- Audible distance (studs) per group: RollOffMinDistance, RollOffMaxDistance.
local RANGE: { [string]: { number } } = {
	Engine = { 14, 220 },
	Movement = { 12, 260 },
	Combat = { 18, 420 },
	Damage = { 16, 360 },
	Cockpit = { 4, 40 },
}

function SoundLibrary.Id(name: string): string?
	local id = SoundIds[name]
	if type(id) == "string" and id ~= "" then
		return id
	end
	return nil
end

function SoundLibrary.Has(name: string): boolean
	return SoundLibrary.Id(name) ~= nil
end

function SoundLibrary.Info(name: string): SoundManifest.Entry?
	return SoundManifest[name]
end

function SoundLibrary.Names(): { string }
	local names = {}
	for name in SoundManifest do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

-- Base volume for a sound before the master volume.
function SoundLibrary.Volume(name: string): number
	local info = SoundManifest[name]
	local group = if info then SoundLibrary.GroupVolume[info.Group] or 0.7 else 0.7
	return group * (TRIM[name] or 1)
end

-- Builds a configured Sound (not playing) or nil when the sound has no
-- uploaded id. `parent` decides whether it is positional (a BasePart or an
-- Attachment) or flat (SoundService, a GUI).
function SoundLibrary.Create(name: string, parent: Instance?, master: number?): Sound?
	local id = SoundLibrary.Id(name)
	local info = SoundManifest[name]
	if not id or not info then
		return nil
	end
	local sound = Instance.new("Sound")
	sound.Name = name
	sound.SoundId = id
	sound.Looped = info.Loop
	sound.Volume = SoundLibrary.Volume(name) * (master or 1)
	local range = RANGE[info.Group] or RANGE.Movement
	sound.RollOffMode = Enum.RollOffMode.InverseTapered
	sound.RollOffMinDistance = range[1]
	sound.RollOffMaxDistance = range[2]
	sound:SetAttribute("BaseVolume", SoundLibrary.Volume(name))
	sound.Parent = parent
	return sound
end

return SoundLibrary
