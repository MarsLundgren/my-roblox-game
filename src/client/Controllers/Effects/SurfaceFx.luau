--!strict
-- Surface-specific footstep / impact particle profiles. Pure: maps the
-- material the gait probe found (and the water flag) to how a footstep looks.
-- Subtle by design: amounts are fractions of Config.Effects.FootstepParticles.

local SurfaceFx = {}

export type Kind = "Dust" | "Sand" | "Grass" | "Mud" | "Grit" | "Snow" | "Metal" | "Wood" | "Splash"

export type Profile = {
	Kind: Kind,
	Color: Color3,
	Amount: number, -- multiplier on the particle count
	Size: number, -- particle start size (studs)
	Speed: number, -- outward speed (studs/s)
	Lifetime: number, -- seconds
	Gravity: number, -- downward acceleration (studs/s^2); negative = drifts up
	Sparks: number, -- metallic sparks per step (0 = none)
	Chunks: number, -- small solid chips per step (0 = none)
	Ring: boolean, -- draw a ground ring on landings
}

local CATEGORY: { [string]: Kind } = {
	Sand = "Sand",
	Sandstone = "Sand",
	Salt = "Sand",
	Ground = "Dust",
	Pebble = "Grit",
	Mud = "Mud",
	Grass = "Grass",
	LeafyGrass = "Grass",
	Snow = "Snow",
	Glacier = "Snow",
	Ice = "Snow",
	Rock = "Grit",
	Slate = "Grit",
	Basalt = "Grit",
	Granite = "Grit",
	Limestone = "Grit",
	CrackedLava = "Grit",
	Concrete = "Grit",
	Pavement = "Grit",
	Asphalt = "Grit",
	Brick = "Grit",
	Cobblestone = "Grit",
	Marble = "Grit",
	ClayRoofTiles = "Grit",
	RoofShingles = "Grit",
	Plaster = "Grit",
	Metal = "Metal",
	DiamondPlate = "Metal",
	CorrodedMetal = "Metal",
	Foil = "Metal",
	Wood = "Wood",
	WoodPlanks = "Wood",
	Cardboard = "Wood",
}

local PROFILES: { [Kind]: Profile } = {
	Dust = {
		Kind = "Dust",
		Color = Color3.fromRGB(150, 132, 108),
		Amount = 1,
		Size = 1.6,
		Speed = 5,
		Lifetime = 1.6,
		Gravity = -0.4,
		Sparks = 0,
		Chunks = 2,
		Ring = true,
	},
	Sand = {
		Kind = "Sand",
		Color = Color3.fromRGB(214, 190, 140),
		Amount = 1.4,
		Size = 1.9,
		Speed = 6,
		Lifetime = 1.9,
		Gravity = -0.3,
		Sparks = 0,
		Chunks = 0,
		Ring = true,
	},
	Grass = {
		Kind = "Grass",
		Color = Color3.fromRGB(104, 112, 70),
		Amount = 0.45,
		Size = 0.9,
		Speed = 3.5,
		Lifetime = 1.0,
		Gravity = 6,
		Sparks = 0,
		Chunks = 3,
		Ring = false,
	},
	Mud = {
		Kind = "Mud",
		Color = Color3.fromRGB(78, 62, 46),
		Amount = 0.7,
		Size = 0.8,
		Speed = 7,
		Lifetime = 0.9,
		Gravity = 30,
		Sparks = 0,
		Chunks = 5,
		Ring = false,
	},
	Grit = {
		Kind = "Grit",
		Color = Color3.fromRGB(150, 150, 146),
		Amount = 0.6,
		Size = 1.1,
		Speed = 4,
		Lifetime = 1.1,
		Gravity = -0.2,
		Sparks = 0,
		Chunks = 3,
		Ring = true,
	},
	Snow = {
		Kind = "Snow",
		Color = Color3.fromRGB(236, 242, 248),
		Amount = 1.3,
		Size = 1.5,
		Speed = 5,
		Lifetime = 1.5,
		Gravity = 1.5,
		Sparks = 0,
		Chunks = 0,
		Ring = true,
	},
	Metal = {
		Kind = "Metal",
		Color = Color3.fromRGB(120, 124, 130),
		Amount = 0.2,
		Size = 0.8,
		Speed = 2,
		Lifetime = 0.6,
		Gravity = 0,
		Sparks = 3,
		Chunks = 0,
		Ring = false,
	},
	Wood = {
		Kind = "Wood",
		Color = Color3.fromRGB(132, 104, 72),
		Amount = 0.35,
		Size = 0.8,
		Speed = 3,
		Lifetime = 0.8,
		Gravity = 4,
		Sparks = 0,
		Chunks = 2,
		Ring = false,
	},
	Splash = {
		Kind = "Splash",
		Color = Color3.fromRGB(200, 226, 240),
		Amount = 1.2,
		Size = 0.6,
		Speed = 11,
		Lifetime = 0.8,
		Gravity = 55,
		Sparks = 0,
		Chunks = 0,
		Ring = true,
	},
}

function SurfaceFx.Category(material: Enum.Material): Kind
	return CATEGORY[material.Name] or "Dust"
end

function SurfaceFx.Profile(material: Enum.Material, water: boolean): Profile
	if water or material == Enum.Material.Water then
		return PROFILES.Splash
	end
	return PROFILES[SurfaceFx.Category(material)]
end

-- Number of particles for a step (`landing` uses Config.Effects.LandingParticles
-- as the base count). Scaled by the pilot's EffectsIntensity setting.
function SurfaceFx.Count(profile: Profile, baseCount: number, intensity: number): number
	return math.max(0, math.floor(baseCount * profile.Amount * math.clamp(intensity, 0, 1) + 0.5))
end

return SurfaceFx
