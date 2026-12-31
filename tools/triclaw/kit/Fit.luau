-- Re-expresses the clips for the bones Studio actually imported. Importers may turn a
-- bone's own axes or change the scale; positions of the joints tell us how.
local Skeleton = require(script.Parent.Skeleton)

local Fit = {}

local function restPose(bone, parentRest, out)
	local rest = parentRest * bone.CFrame
	out[bone.Name] = rest
	for _, child in bone:GetChildren() do
		if child:IsA("Bone") then
			restPose(child, rest, out)
		end
	end
	return out
end

-- Orientation of the whole rig, read from joint positions only.
local function frameOf(rest)
	local origin = rest.Root.Position
	local up = rest.Body.Position - origin
	local front = rest.Petal_Front_1.Position - rest.Bulb.Position
	local look = (front - up.Unit * front:Dot(up.Unit)).Unit
	local right = look:Cross(up.Unit)
	return CFrame.fromMatrix(Vector3.zero, right, up.Unit, -look), up.Magnitude
end

function Fit.measure(rootBone)
	local actual = restPose(rootBone, CFrame.new(), {})
	for name in Skeleton do
		if not actual[name] then
			error(`[Triclaw] the imported model has no bone called {name}. Import Triclaw.fbx again.`, 0)
		end
	end
	local want, wantHeight = frameOf(Skeleton)
	local have, haveHeight = frameOf(actual)
	local turn = have * want:Inverse()
	local scale = haveHeight / wantHeight
	local axes = {}
	for name, rest in Skeleton do
		axes[name] = rest.Rotation:Inverse() * turn:Inverse() * actual[name].Rotation
	end
	return { axes = axes, scale = scale }
end

function Fit.apply(sequence, fit)
	for _, pose in sequence:GetDescendants() do
		local axis = pose:IsA("Pose") and fit.axes[pose.Name]
		if axis then
			local cf = pose.CFrame
			local rotation = axis:Inverse() * cf.Rotation * axis
			pose.CFrame = rotation + axis:Inverse() * (cf.Position * fit.scale)
		end
	end
	return sequence
end

return Fit
