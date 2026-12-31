-- Plays every clip in turn so you can check the import. Studio only; delete it when you are done.
if not game:GetService("RunService"):IsStudio() then
	return
end
local model = script.Parent
for _, part in model:GetDescendants() do
	if part:IsA("BasePart") then
		part.Anchored = true -- only while testing, so it does not fall over
	end
end
local tracks = require(model.TriclawAnimator).load(model)
while true do
	for _, name in { "Idle", "Walk", "Sprint", "Latch", "Attack1", "Attack2", "Attack3", "Death" } do
		local track = tracks[name]
		if track then
			print("[Triclaw] playing", name)
			track:Play(0.2)
			task.wait(if track.Looped then 4 else math.max(track.Length, 1) + 0.6)
			track:Stop(0.25)
		end
	end
end
