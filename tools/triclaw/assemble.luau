-- lune run tools/triclaw/assemble.luau <uploaded.rbxm> <glow image id> <out.rbxm>
-- Turns the model Roblox made from Triclaw.fbx into the finished one: animations, glow and scripts inside.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local input, glow, output = process.args[1], process.args[2], process.args[3]

local kit = roblox.deserializeModel(fs.readFile("assets/triclaw/TriclawKit.rbxm"))[1]
local model = roblox.deserializeModel(fs.readFile(input))[1]
local part = model:FindFirstChildWhichIsA("MeshPart")

local cache, env = {}, nil
local function load(module)
	if cache[module.Name] == nil then
		local e = table.clone(env)
		e.script = module
		cache[module.Name] = luau.load(luau.compile(module.Source), { debugName = module.Name, environment = e, injectGlobals = true })()
	end
	return cache[module.Name]
end
env = { require = load, CFrame = roblox.CFrame, Vector3 = roblox.Vector3, Instance = roblox.Instance, game = {}, workspace = {} }
load(kit.Install)(model)

-- the brain replaces the looping preview
model.Preview:Destroy()
local poses = model:FindFirstChild("InitialPoses")
if poses then
	poses:Destroy() -- leftovers from Roblox's importer
end
roblox.deserializeModel(fs.readFile("assets/triclaw/TriclawAI.rbxm"))[1].Parent = model

model.Name = "Triclaw"
model.PrimaryPart = part
part.Anchored = true
local skin = part:FindFirstChildWhichIsA("SurfaceAppearance")
skin.EmissiveMaskContent = roblox.Content.fromUri(`rbxassetid://{glow}`)
skin.EmissiveStrength = 3
fs.writeFile(output, roblox.serializeModel({ model }))

-- read the written file back and compare every joint with the pose that was animated in Blender
model = roblox.deserializeModel(fs.readFile(output))[1]
part = model:FindFirstChildWhichIsA("MeshPart")
local skeleton = load(kit.Skeleton)
local worst, joints, clips = 0, 0, 0
local function solve(pose, parentWorld, restOf, out)
	local world = parentWorld * restOf(pose.Name) * pose.CFrame
	out[pose.Name] = world
	for _, child in pose:GetChildren() do
		solve(child, world, restOf, out)
	end
	return out
end
local bones, parentOf = {}, {}
for _, b in part:GetDescendants() do
	if b.ClassName == "Bone" then
		bones[b.Name], parentOf[b.Name] = b, b.Parent.Name
	end
end
for _, original in kit.Animations:GetChildren() do
	local fitted = model.Animations:FindFirstChild(original.Name):GetChildren()
	clips += 1
	for i, keyframe in original:GetChildren() do
		assert(fitted[i].Time == keyframe.Time)
		if i % 4 ~= 1 then
			continue
		end
		local a = solve(keyframe:FindFirstChild("Root", true), roblox.CFrame.new(), function(n)
			return if n == "Root" then skeleton.Root else skeleton[parentOf[n]]:Inverse() * skeleton[n]
		end, {})
		local b = solve(fitted[i]:FindFirstChild("Root", true), part.CFrame, function(n)
			return bones[n].CFrame
		end, {})
		for n, cf in a do
			worst = math.max(worst, (cf.Position - b[n].Position).Magnitude)
			joints += 1
		end
	end
end
assert(clips == 8 and worst < 0.02, `worst joint error {worst}`)
print(string.format("PASS  %d clips, %d joints, worst error %.4f studs", clips, joints, worst))
for _, child in model:GetChildren() do
	print(child.ClassName, child.Name, #child:GetChildren())
end
for _, s in model.Animations:GetChildren() do
	print("  ", s.ClassName, s.Name, s.Loop, #s:GetChildren(), s:GetChildren()[1]:GetChildren()[1].Name)
end
print("glow", skin.EmissiveMaskContent, "size", part.Size, "front petal is at", (part.CFrame * bones.Root.CFrame * bones.Body.CFrame * bones.Bulb.CFrame * bones.Petal_Front_1.CFrame).Position)
