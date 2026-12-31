-- Loads the Triclaw clips and hands back ready AnimationTracks.
--
--   local tracks = require(model.TriclawAnimator).load(model)
--   tracks.Walk:Play()
--   tracks.Attack1:GetMarkerReachedSignal("WeakPointOpen"):Connect(...)
--
-- A live game only plays published animations. In Studio, right-click each KeyframeSequence in
-- the model's Animations folder, choose Save to Roblox, and paste the ids here.
local TriclawAnimator = {}

TriclawAnimator.Ids = {
	Idle = 0,
	Walk = 0,
	Sprint = 0,
	Latch = 0,
	Attack1 = 0,
	Attack2 = 0,
	Attack3 = 0,
	Death = 0,
}

-- Studs per second at which the feet grip the ground at normal playback speed.
TriclawAnimator.GroundSpeed = { Walk = 6.9, Sprint = 26.3 }

local function contentFor(name, sequence)
	local id = TriclawAnimator.Ids[name]
	if id and id ~= 0 then
		return `rbxassetid://{id}`
	end
	if game:GetService("RunService"):IsStudio() and sequence then
		return game:GetService("KeyframeSequenceProvider"):RegisterKeyframeSequence(sequence)
	end
	warn(`[Triclaw] {name} has no published id yet`)
	return nil
end

function TriclawAnimator.load(model)
	local animator = model:FindFirstChildWhichIsA("Animator", true)
	local folder = model:FindFirstChild("Animations")
	local tracks = {}
	for name in TriclawAnimator.Ids do
		local content = contentFor(name, folder and folder:FindFirstChild(name))
		if content then
			local animation = Instance.new("Animation")
			animation.Name = name
			animation.AnimationId = content
			tracks[name] = animator:LoadAnimation(animation)
		end
	end
	if tracks.Death then
		-- stay down instead of standing back up when the clip ends
		tracks.Death:GetMarkerReachedSignal("Dead"):Connect(function()
			tracks.Death:AdjustSpeed(0)
		end)
	end
	return tracks
end

-- Match a looping gait to how fast the alien is really moving, so the feet do not slide.
function TriclawAnimator.setGroundSpeed(track, name, studsPerSecond)
	track:AdjustSpeed(studsPerSecond / TriclawAnimator.GroundSpeed[name])
end

return TriclawAnimator
