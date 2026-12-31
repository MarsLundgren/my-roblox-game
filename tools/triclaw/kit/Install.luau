-- Run once in the Studio command bar, with the imported Triclaw selected:
--   require(game.ServerStorage.TriclawKit.Install)()
local Fit = require(script.Parent.Fit)

local function findModel()
	for _, item in game:GetService("Selection"):Get() do
		if item:FindFirstChild("Petal_Front_1", true) then
			return item:IsA("Model") and item or item:FindFirstAncestorWhichIsA("Model")
		end
	end
	local bone = workspace:FindFirstChild("Petal_Front_1", true)
	return bone and bone:FindFirstAncestorWhichIsA("Model")
end

return function(model)
	model = model or findModel()
	assert(model, "[Triclaw] import Triclaw.fbx into the Workspace first, then select it")
	local rootBone = model:FindFirstChild("Body", true)
	rootBone = rootBone and rootBone.Parent
	assert(rootBone and rootBone:IsA("Bone"), "[Triclaw] no Root bone found; import with the rig, not as a plain mesh")

	local fit = Fit.measure(rootBone)
	local old = model:FindFirstChild("Animations")
	if old then
		old:Destroy()
	end
	local animations = script.Parent.Animations:Clone()
	local part = rootBone.Parent
	for _, sequence in animations:GetChildren() do
		Fit.apply(sequence, fit)
		for _, keyframe in sequence:GetChildren() do
			local top = keyframe:FindFirstChildWhichIsA("Pose")
			top.Name = part.Name
		end
	end
	animations.Parent = model

	if not model:FindFirstChildWhichIsA("Humanoid") then
		local controller = model:FindFirstChildWhichIsA("AnimationController") or Instance.new("AnimationController")
		controller.Parent = model
		if not controller:FindFirstChildWhichIsA("Animator") then
			Instance.new("Animator").Parent = controller
		end
	end
	for _, name in { "TriclawAnimator", "Preview" } do
		if not model:FindFirstChild(name) then
			script.Parent[name]:Clone().Parent = model
		end
	end
	print(`[Triclaw] installed on {model:GetFullName()}. Scale {string.format("%.2f", fit.scale)}. Press Run (F8) to see every animation.`)
	return model
end
