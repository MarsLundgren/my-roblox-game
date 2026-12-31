-- lune run tools/triclaw/test_showcase.luau [pose_dump]
-- Runs the showcase scripts against stand-ins that accept only the documented Roblox calls.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local process = require("@lune/process")
local place = roblox.deserializePlace(fs.readFile("assets/triclaw/Triclaw_Showcase.rbxl"))
local kit = place:GetService("ReplicatedStorage").Triclaw
local source = place:GetService("StarterPlayer").StarterPlayerScripts.Showcase.Source

local function strict(name, members)
	return setmetatable(members, {
		__index = function(_, k) error(`{name} has no member {k}`, 2) end,
	})
end

local B64 = {}
for i, c in string.split("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", "") do B64[string.byte(c)] = i - 1 end
local function base64(b)
	local n = buffer.len(b); local pad = 0
	while buffer.readu8(b, n - 1 - pad) == 61 do pad += 1 end
	local out = buffer.create(n // 4 * 3 - pad); local o = 0
	for i = 0, n - 4, 4 do
		local v = 0
		for k = 0, 3 do v = v * 64 + (B64[buffer.readu8(b, i + k)] or 0) end
		for k = 2, 0, -1 do
			if o < buffer.len(out) then buffer.writeu8(out, o, v // 256 ^ k % 256); o += 1 end
		end
	end
	return out
end

local encoding = strict("EncodingService", {
	Base64Decode = function(_, b) return base64(b) end,
	DecompressBuffer = function(_, b, a)
		assert(a == "Zstd"); local r = serde.decompress("zstd", b)
		return if type(r) == "string" then buffer.fromstring(r) else r
	end,
})
local http = strict("HttpService", { JSONDecode = function(_, s) return serde.decode("json", s) end })

local kinds, faces, values, created, writes = {}, {}, {}, {}, 0
local nextId = 0
local mesh = strict("EditableMesh", {
	BatchAdd = function(_, kind, list)
		local ids = {}
		for i = 1, #list do
			nextId += 1; ids[i] = nextId; kinds[nextId] = kind; values[nextId] = list[i]
			if kind == "Face" then
				assert(#list[i] == 3); for _, v in list[i] do assert(kinds[v] == "Vertex") end
			elseif kind == "Vertex" then
				local p = list[i]; assert(p.X == p.X)
			end
		end
		created[kind] = #list
		return ids
	end,
	BatchSetFaceAttributes = function(_, ids, lists)
		assert(#ids == #lists); local kind = kinds[lists[1][1]]
		for i, id in ids do assert(kinds[id] == "Face"); for _, a in lists[i] do assert(kinds[a] == kind) end end
		faces[kind] = #ids
	end,
	BatchSetValues = function(_, ids, list) assert(#ids == #list); writes += 1 end,
})
local images = {}
local function newPart()
	return { ClassName = "MeshPart" }
end
local thePart, skin
local assets = strict("AssetService", {
	CreateEditableMesh = function() return mesh end,
	CreateMeshPartAsync = function(_, c, o) assert(c.object == mesh and o.CollisionFidelity == "Box" and o.RenderFidelity == "Precise"); thePart = newPart(); return thePart end,
	CreateEditableImage = function(_, o)
		assert(o.Size.X <= 1024)
		return strict("EditableImage", { WritePixelsBuffer = function(self, _, size, b) assert(buffer.len(b) == size.X * size.Y * 4); rawset(self, "b", b) end })
	end,
	CreateSurfaceAppearanceAsync = function(_, maps)
		local allowed = { ColorMap = 1, NormalMap = 1, RoughnessMap = 1, MetalnessMap = 1, EmissiveMask = 1 }
		for k, v in maps do assert(allowed[k], k); images[k] = rawget(v.object, "b") end
		skin = {}; return skin
	end,
})
local function enum(items) return strict("Enum item", items) end
local realEnum = roblox.Enum
local Enum = setmetatable({
	MeshAttribute = enum({ Vertex = "Vertex", Normal = "Normal", UV = "UV", Face = "Face" }),
	CompressionAlgorithm = enum({ Zstd = "Zstd" }),
	CollisionFidelity = enum({ Box = "Box" }), RenderFidelity = enum({ Precise = "Precise" }),
}, { __index = function(_, k) return realEnum[k] end })

-- instances with checked class names, real property types where Lune knows them
local buttons = {}
local function fakeInstance(class)
	local real = roblox.Instance.new(class)
	local own = {}
	if class == "TextButton" then
		own.Activated = { Connect = function(_, f) buttons[real.Text] = f end }
	end
	return setmetatable({}, {
		__index = function(_, k)
			if own[k] ~= nil then return own[k] end
			if k == "Destroy" then return function() end end
			return real[k]
		end,
		__newindex = function(_, k, v)
			if k == "Parent" then own.Parent = v else real[k] = v end
		end,
	})
end
local step
local player = { WaitForChild = function(_, n) assert(n == "PlayerGui"); return {} end }
local services = {
	EncodingService = encoding, HttpService = http, AssetService = assets,
	Players = { LocalPlayer = player }, RunService = strict("RunService", { PreRender = { Connect = function(_, f) step = f end } }),
}
local function wrap(inst)
	return setmetatable({}, { __index = function(_, k)
		if k == "WaitForChild" then return function(_, n) return wrap(assert(inst:FindFirstChild(n), n)) end end
		if k == "real" then return inst end
		if k == "Parent" then return wrap(inst.Parent) end
		return inst[k]
	end })
end
services.ReplicatedStorage = wrap(place:GetService("ReplicatedStorage"))
local alien
local env = {
	game = { GetService = function(_, n) return assert(services[n], n) end, IsLoaded = function() return true end },
	Enum = Enum, CFrame = roblox.CFrame, Vector3 = roblox.Vector3, Vector2 = roblox.Vector2, UDim = roblox.UDim, UDim2 = roblox.UDim2,
	Color3 = roblox.Color3, Instance = { new = fakeInstance }, Content = { fromObject = function(o) return { object = o } end },
	workspace = {}, warn = function(...) error(table.concat({ ... }, " ")) end,
}
local function run(text, name)
	return luau.load(luau.compile(text), { debugName = name, environment = env, injectGlobals = true })()
end
env.require = function(m)
	env.script = m; alien = run(m.Source, "Alien"); return alien
end
local clock = os.clock()
run(source, "Showcase")
print(string.format("PASS  built: %d vertices, %d faces, %d uv sets, in %.1f s without native code", created.Vertex, created.Face, faces.UV, os.clock() - clock))
assert(faces.Normal == created.Face and skin.EmissiveStrength == 3 and thePart.Anchored)

local meta = alien.meta
-- every button, all the way through, at a few frame rates
local cost, steps, reach = 0, 0, 0
local h = meta.half
for _, name in { "Idle", "Walk", "Sprint", "Latch", "Attack 1", "Attack 2", "Attack 3", "Death", "Play all" } do
	assert(buttons[name], name)()
	for i = 1, if name == "Play all" then 230 else 12 do
		local s = os.clock(); step(if name == "Play all" then 0.2 else 0.13); cost += os.clock() - s; steps += 1
		if i % 6 == 0 then
			for k = 1, meta.verts, 7 do
				local p = alien.positions[k]
				reach = math.max(reach, math.abs(p.X) - h[1], math.abs(p.Y) - h[2], math.abs(p.Z) - h[3])
				assert(p.X == p.X)
			end
		end
	end
end
assert(reach <= 0, "a vertex left the box")
print(string.format("PASS  %d frames played, every vertex stays inside the part, %.1f ms a frame without native code", steps, cost / steps * 1000))

if process.args[1] then
	local out = {}
	for name, clip in meta.clips do
		local t = clip.length * 0.41
		alien.deform(alien.sample(name, t))
		local row = {}
		for k = 1, meta.verts, 11 do
			local p = alien.positions[k] + alien.centre
			table.insert(row, { p.X, p.Y, p.Z })
		end
		out[name] = { t = t, p = row }
	end
	fs.writeFile(process.args[1] .. ".json", serde.encode("json", out))
	fs.writeFile(process.args[1] .. ".color", buffer.tostring(images.ColorMap))
end
