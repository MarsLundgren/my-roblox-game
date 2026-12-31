--!native
--!optimize 2
-- Unpacks the stored alien and works out where every vertex is for a given pose.
local EncodingService = game:GetService("EncodingService")
local HttpService = game:GetService("HttpService")

local Alien = {}

local data = script.Parent:WaitForChild("Data")
local meta = HttpService:JSONDecode(data:WaitForChild("Meta").Value)
Alien.meta = meta

local function unpack(name)
	local parts = table.create(meta.parts[name])
	for i = 1, meta.parts[name] do
		parts[i] = data:WaitForChild(`{name}_{i}`).Value
	end
	local packed = EncodingService:Base64Decode(buffer.fromstring(table.concat(parts)))
	return EncodingService:DecompressBuffer(packed, Enum.CompressionAlgorithm.Zstd)
end

-- mesh ------------------------------------------------------------------------------------

local count = meta.verts
local centre = Vector3.new(meta.centre[1], meta.centre[2], meta.centre[3])
local half = Vector3.new(meta.half[1], meta.half[2], meta.half[3])
Alien.centre = centre
Alien.positions = table.create(count + 6) :: { Vector3 }
Alien.normals = table.create(count + 6) :: { Vector3 }
Alien.uvs = table.create(count + 6) :: { Vector2 }
Alien.triangles = table.create(meta.tris + 2) :: { { number } }

local restPosition = table.create(count) :: { Vector3 }
local restNormal = table.create(count) :: { Vector3 }
local weight = table.create(count) :: { number }
local boneA = table.create(count) :: { number }
local boneB = table.create(count) :: { number }

do
	local b = unpack("Mesh")
	local f32, u8, u16 = buffer.readf32, buffer.readu8, buffer.readu16
	local n, uv, w, j, f = count * 12, count * 24, count * 32, count * 36, count * 38
	for i = 0, count - 1 do
		restPosition[i + 1] = Vector3.new(f32(b, i * 12), f32(b, i * 12 + 4), f32(b, i * 12 + 8))
		restNormal[i + 1] = Vector3.new(f32(b, n + i * 12), f32(b, n + i * 12 + 4), f32(b, n + i * 12 + 8))
		Alien.uvs[i + 1] = Vector2.new(f32(b, uv + i * 8), f32(b, uv + i * 8 + 4))
		weight[i + 1] = f32(b, w + i * 4)
		boneA[i + 1] = u8(b, j + i * 2)
		boneB[i + 1] = u8(b, j + i * 2 + 1)
	end
	for i = 0, meta.tris - 1 do
		Alien.triangles[i + 1] = { u16(b, f + i * 6) + 1, u16(b, f + i * 6 + 2) + 1, u16(b, f + i * 6 + 4) + 1 }
	end
	-- two specks in opposite corners keep the part's size and centre fixed while it moves
	for side = 0, 1 do
		local corner = if side == 0 then half else -half
		local s = if side == 0 then -0.002 else 0.002
		for k, p in { corner, corner + Vector3.new(s, 0, 0), corner + Vector3.new(0, s, 0) } do
			local at = count + side * 3 + k
			Alien.positions[at], Alien.normals[at], Alien.uvs[at] = p, Vector3.yAxis, Vector2.zero
		end
		Alien.triangles[meta.tris + side + 1] = { count + side * 3 + 1, count + side * 3 + 2, count + side * 3 + 3 }
	end
end

-- poses -----------------------------------------------------------------------------------

local boneCount = #meta.bones
local localRest, inverseRest, parentOf = {}, {}, {}
do
	local rest = {}
	for i, bone in meta.bones do
		rest[i] = CFrame.new(table.unpack(bone.rest))
		inverseRest[i] = rest[i]:Inverse()
		parentOf[i] = bone.parent
		localRest[i] = if bone.parent > 0 then inverseRest[bone.parent] * rest[i] else rest[i]
	end
end

local frames = {}
do
	local b = unpack("Clips")
	local at = 0
	local f32 = buffer.readf32
	for i = 1, buffer.len(b) // (boneCount * 28) do
		local pose = table.create(boneCount)
		for k = 1, boneCount do
			pose[k] = CFrame.new(f32(b, at), f32(b, at + 4), f32(b, at + 8), f32(b, at + 12), f32(b, at + 16), f32(b, at + 20), f32(b, at + 24))
			at += 28
		end
		frames[i] = pose
	end
end

function Alien.sample(name, t)
	local clip = meta.clips[name]
	local last = clip.frames - 1
	local f = if clip.loop then (t * meta.fps) % last else math.clamp(t * meta.fps, 0, last)
	local low = math.min(math.floor(f), last - 1)
	local a, b, k = frames[clip.first + low + 1], frames[clip.first + low + 2], f - low
	local pose = table.create(boneCount)
	for i = 1, boneCount do
		pose[i] = a[i]:Lerp(b[i], k)
	end
	return pose
end

function Alien.blend(from, to, k)
	local pose = table.create(boneCount)
	for i = 1, boneCount do
		pose[i] = from[i]:Lerp(to[i], k)
	end
	return pose
end

local world = table.create(boneCount)
local axisX = table.create(boneCount, Vector3.zero) :: { Vector3 }
local axisY = table.create(boneCount, Vector3.zero) :: { Vector3 }
local axisZ = table.create(boneCount, Vector3.zero) :: { Vector3 }
local offset = table.create(boneCount, Vector3.zero) :: { Vector3 }

-- Fills Alien.positions and Alien.normals for the pose.
function Alien.deform(pose)
	for i = 1, boneCount do
		local parent = parentOf[i]
		world[i] = (if parent > 0 then world[parent] * localRest[i] else localRest[i]) * pose[i]
		local m = world[i] * inverseRest[i]
		axisX[i], axisY[i], axisZ[i], offset[i] = m.RightVector, m.UpVector, -m.LookVector, m.Position - centre
	end
	local positions: { Vector3 }, normals: { Vector3 } = Alien.positions, Alien.normals
	for i = 1, count do
		local a: number, b: number = boneA[i], boneB[i]
		local p: Vector3, n: Vector3 = restPosition[i], restNormal[i]
		local x: Vector3, y: Vector3, z: Vector3, o: Vector3 = axisX[a], axisY[a], axisZ[a], offset[a]
		if a ~= b then
			local w: number = weight[i]
			local v: number = 1 - w
			x = x * w + axisX[b] * v
			y = y * w + axisY[b] * v
			z = z * w + axisZ[b] * v
			o = o * w + offset[b] * v
		end
		positions[i] = x * p.X + y * p.Y + z * p.Z + o
		normals[i] = (x * n.X + y * n.Y + z * n.Z).Unit
	end
end

-- textures --------------------------------------------------------------------------------

-- RGBA pixels, ready for EditableImage:WritePixelsBuffer.
function Alien.pixels(name)
	local size, channels = meta.textures[name][1], meta.textures[name][2]
	local planes = unpack(name)
	local total = size * size
	local out = buffer.create(total * 4)
	buffer.fill(out, 0, 255)
	for c = 0, 2 do
		local from = if channels == 3 then c * total else 0
		local value = 0
		for i = 0, total - 1 do
			value = bit32.band(value + buffer.readu8(planes, from + i), 255)
			buffer.writeu8(out, i * 4 + c, value)
		end
	end
	return out, size
end

return Alien
