--!strict
-- Pilot level curve. XP is cumulative; levels are derived, never stored as truth.

local Config = require(script.Parent.Parent.Config)

local Experience = {}

-- XP needed to go from `level` to `level + 1`.
function Experience.Requirement(level: number): number
	local p = Config.Progression
	return math.floor(p.BaseXP * p.Growth ^ (math.max(level, 1) - 1) + 0.5)
end

-- Total XP needed to reach `level` from level 1.
function Experience.TotalFor(level: number): number
	local total = 0
	for l = 1, math.max(level, 1) - 1 do
		total += Experience.Requirement(l)
	end
	return total
end

export type Progress = { Level: number, IntoLevel: number, Needed: number, Fraction: number, Max: boolean }

function Experience.FromXP(xp: number): Progress
	local p = Config.Progression
	local level = 1
	local remaining = math.max(0, math.floor(xp))
	while level < p.MaxLevel do
		local need = Experience.Requirement(level)
		if remaining < need then
			return { Level = level, IntoLevel = remaining, Needed = need, Fraction = remaining / need, Max = false }
		end
		remaining -= need
		level += 1
	end
	return { Level = p.MaxLevel, IntoLevel = 0, Needed = 0, Fraction = 1, Max = true }
end

return Experience
