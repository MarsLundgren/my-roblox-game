-- lune run tools/triclaw/test_kit.luau
-- Installs the kit on fake imports whose bones have different axes, facing and scale, and
-- checks that every joint still lands where Blender put it.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Instance, CFrame, Vector3 = roblox.Instance, roblox.CFrame, roblox.Vector3

local PATH = "assets/triclaw/TriclawKit.rbxm"

local function newKit()
	local kit = roblox.deserializeModel(fs.readFile(PATH))[1]
	local cache, env = {}, nil
	local function load(module)
		if cache[module.Name] == nil then
			local e = table.clone(env)
			e.script = module
			cache[module.Name] = luau.load(luau.compile(module.Source), { debugName = module.Name, environment = e, injectGlobals = true })()
		end
		return cache[module.Name]
	end
	env = {
		require = load, CFrame = CFrame, Vector3 = Vector3, Instance = Instance,
		game = { GetService = function() return { Get = function() return {} end } end },
		workspace = Instance.new("Model"), print = function() end,
	}
	return kit, load
end

local function fakeImport(skeleton, animations, turn, scale, scramble)
	local model, part = Instance.new("Model"), Instance.new("MeshPart")
	part.Name, part.Parent = "Triclaw", model
	local rest, bones = {}, {}
	local rng = 7
	local function random()
		rng = (rng * 1103515245 + 12345) % 2147483648
		return rng / 2147483648 * 6
	end
	local function build(pose, parent)
		local bone = Instance.new("Bone")
		bone.Name = pose.Name
		local axis = if scramble then CFrame.Angles(random(), random(), random()) else CFrame.new()
		local want = skeleton[pose.Name]
		rest[bone.Name] = turn * (want.Rotation + want.Position * scale) * axis
		bone.CFrame = (if parent:IsA("Bone") then rest[parent.Name] else CFrame.new()):Inverse() * rest[bone.Name]
		bone.Parent = parent
		bones[bone.Name] = bone
		for _, child in pose:GetChildren() do
			build(child, bone)
		end
	end
	build(animations.Idle:FindFirstChildWhichIsA("Keyframe"):FindFirstChild("Root", true), part)
	return model, bones
end

local function solve(pose, parentWorld, restOf, out)
	local world = parentWorld * restOf(pose.Name) * pose.CFrame
	out[pose.Name] = world
	for _, child in pose:GetChildren() do
		solve(child, world, restOf, out)
	end
	return out
end

local cases = {
	{ "as exported", CFrame.new(), 1, false },
	{ "bone axes changed", CFrame.new(), 1, true },
	{ "turned around, double size", CFrame.Angles(0, math.pi, 0), 2, true },
	{ "lying on its back, 0.01 scale", CFrame.Angles(-math.pi / 2, 0.4, 0), 0.01, true },
}
local failed = false
for _, case in cases do
	local name, turn, scale, scramble = table.unpack(case)
	local kit, load = newKit()
	local skeleton = load(kit.Skeleton)
	local model, bones = fakeImport(skeleton, kit.Animations, turn, scale, scramble)
	load(kit.Install)(model)
	assert(model:FindFirstChildWhichIsA("AnimationController"):FindFirstChildWhichIsA("Animator"), "no Animator")
	assert(model:FindFirstChild("TriclawAnimator") and model:FindFirstChild("Preview"), "scripts missing")
	local worst, count = 0, 0
	for _, original in kit.Animations:GetChildren() do
		local fitted = model.Animations:FindFirstChild(original.Name):GetChildren()
		for i, keyframe in original:GetChildren() do
			if i % 5 ~= 1 then
				continue
			end
			local parentOf = {}
			local a = solve(keyframe:FindFirstChild("Root", true), CFrame.new(), function(n)
				local p = bones[n].Parent
				return if p:IsA("Bone") then skeleton[p.Name]:Inverse() * skeleton[n] else skeleton[n]
			end, {})
			local b = solve(fitted[i]:FindFirstChild("Root", true), CFrame.new(), function(n)
				return bones[n].CFrame
			end, {})
			for n, cf in a do
				local want = turn * (cf.Position * scale)
				worst = math.max(worst, (want - b[n].Position).Magnitude / scale)
				count += 1
			end
		end
	end
	local ok = worst < 0.02 and count > 1000
	failed = failed or not ok
	print(`{if ok then "PASS" else "FAIL"}  {name}: worst joint error {string.format("%.4f", worst)} studs over {count} joints`)
end
if failed then
	error("kit test failed")
end
