-- Builds the alien when the game starts and plays its animations.
local AssetService = game:GetService("AssetService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ORDER = { "Idle", "Walk", "Sprint", "Latch", "Attack1", "Attack2", "Attack3", "Death" }
local LABEL = { Attack1 = "Attack 1", Attack2 = "Attack 2", Attack3 = "Attack 3" }
local HOLD = { Idle = 5, Walk = 6, Sprint = 6, Latch = 2, Attack1 = 1, Attack2 = 0.8, Attack3 = 0.8, Death = 2.5 }
local RADIUS = { Walk = 14, Sprint = 30 }
local WALL_START = CFrame.new(28, 0, 0) * CFrame.Angles(0, -math.pi / 2, 0) -- the wall is 8 studs ahead of this

-- interface -------------------------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "TriclawShowcase"
gui.ResetOnSpawn = false

local function label(props)
	local item = Instance.new(props.Class or "TextLabel")
	item.Font = Enum.Font.GothamMedium
	item.TextSize = props.TextSize or 18
	item.TextColor3 = props.Color or Color3.fromRGB(245, 236, 232)
	item.BackgroundColor3 = props.Background or Color3.fromRGB(43, 26, 32)
	item.BorderSizePixel = 0
	item.Text = props.Text or ""
	item.Size = props.Size
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = item
	item.Parent = props.Parent or gui
	return item
end

local status = label({ Size = UDim2.fromOffset(420, 44), Text = "Building the alien..." })
status.AnchorPoint = Vector2.new(0.5, 0)
status.Position = UDim2.new(0.5, 0, 0, 60)
status.TextWrapped = true

local weak = label({ Size = UDim2.fromOffset(220, 40), Text = "Weak point open", Background = Color3.fromRGB(226, 86, 31), Color = Color3.fromRGB(29, 15, 16) })
weak.AnchorPoint = Vector2.new(0.5, 0)
weak.Position = UDim2.new(0.5, 0, 0, 60)
weak.Visible = false
gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")

-- building --------------------------------------------------------------------------------

local function build()
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end
	local Alien = require(ReplicatedStorage:WaitForChild("Triclaw"):WaitForChild("Alien"))
	Alien.deform(Alien.sample("Idle", 0))

	local mesh = AssetService:CreateEditableMesh()
	assert(mesh, "Roblox did not allow a new mesh")
	local vertices = mesh:BatchAdd(Enum.MeshAttribute.Vertex, Alien.positions)
	local normals = mesh:BatchAdd(Enum.MeshAttribute.Normal, Alien.normals)
	local uvs = mesh:BatchAdd(Enum.MeshAttribute.UV, Alien.uvs)
	local faces, faceNormals, faceUvs = {}, {}, {}
	for i, t in Alien.triangles do
		faces[i] = { vertices[t[1]], vertices[t[2]], vertices[t[3]] }
		faceNormals[i] = { normals[t[1]], normals[t[2]], normals[t[3]] }
		faceUvs[i] = { uvs[t[1]], uvs[t[2]], uvs[t[3]] }
	end
	local faceIds = mesh:BatchAdd(Enum.MeshAttribute.Face, faces)
	mesh:BatchSetFaceAttributes(faceIds, faceNormals)
	mesh:BatchSetFaceAttributes(faceIds, faceUvs)

	local part = AssetService:CreateMeshPartAsync(Content.fromObject(mesh), {
		CollisionFidelity = Enum.CollisionFidelity.Box,
		RenderFidelity = Enum.RenderFidelity.Precise,
	})
	part.Name = "Triclaw"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Color = Color3.fromRGB(120, 92, 88)

	-- the alien still works without its skin, so a texture problem only gives a warning
	local ok, problem = pcall(function()
		local function image(name)
			local pixels, size = Alien.pixels(name)
			local picture = AssetService:CreateEditableImage({ Size = Vector2.new(size, size) })
			picture:WritePixelsBuffer(Vector2.zero, Vector2.new(size, size), pixels)
			return Content.fromObject(picture)
		end
		local skin = AssetService:CreateSurfaceAppearanceAsync({
			ColorMap = image("Color"),
			NormalMap = image("Normal"),
			RoughnessMap = image("Roughness"),
			MetalnessMap = image("Metalness"),
			EmissiveMask = image("EmissiveMask"),
		})
		skin.EmissiveStrength = 3
		skin.Parent = part
	end)
	if not ok then
		warn("[Triclaw] the texture could not be made:", problem)
	end
	part.Parent = workspace
	return Alien, mesh, part, vertices, normals
end

local built, Alien, mesh, part, vertices, normals = pcall(build)
if not built then
	status.Size = UDim2.fromOffset(620, 110)
	status.Text = `The alien could not be built: {Alien}`
	error(Alien, 0)
end
status:Destroy()

-- playing ---------------------------------------------------------------------------------

local clips = Alien.meta.clips
local current, clock, travelled = "Idle", 0, 0
local pose = Alien.sample("Idle", 0)
local fadeFrom, fade = nil, 1
local demo, demoIndex = true, 1
local rest = 0
local buttons = {}

local function ease(a, b, t)
	local k = math.clamp((t - a) / (b - a), 0, 1)
	return k * k * (3 - 2 * k)
end

-- Clips play on the spot; this is the travel a game script would add.
local function placeFor(name, t)
	if RADIUS[name] then
		local r = RADIUS[name]
		local a = travelled / r
		local at = Vector3.new(math.sin(a) * r, 0, r - math.cos(a) * r)
		return CFrame.lookAt(at, at + Vector3.new(math.cos(a), 0, math.sin(a)))
	elseif name == "Latch" then
		local m = clips.Latch.markers
		local k = ease(m.Launch - 0.02, m.Impact, t)
		return WALL_START
			* CFrame.new(0, 7 * k + 1.2 * math.sin(math.pi * k), -8 * k)
			* CFrame.Angles(math.pi / 2 * ease(m.Launch + 0.04, m.Impact - 0.02, t), 0, 0)
	elseif name == "Attack1" then
		local m = clips.Attack1.markers
		return CFrame.new(0, 0, -10 * ease(m.Launch - 0.02, m.Hit + 0.04, t))
	end
	return CFrame.identity
end

local function play(name)
	local before = placeFor(current, clock).Position
	current, clock, travelled = name, 0, 0
	local moved = (placeFor(name, 0).Position - before).Magnitude > 1
	fadeFrom, fade = if moved then nil else pose, if moved then 1 else 0
	for key, button in buttons do
		local on = key == name
		button.BackgroundColor3 = if on then Color3.fromRGB(226, 86, 31) else Color3.fromRGB(43, 26, 32)
		button.TextColor3 = if on then Color3.fromRGB(29, 15, 16) else Color3.fromRGB(245, 236, 232)
	end
end

local bar = Instance.new("Frame")
bar.AnchorPoint = Vector2.new(0.5, 1)
bar.Position = UDim2.new(0.5, 0, 1, -16)
bar.Size = UDim2.new(1, -32, 0, 92)
bar.BackgroundTransparency = 1
bar.Parent = gui
local layout = Instance.new("UIListLayout")
layout.FillDirection = Enum.FillDirection.Horizontal
layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Padding = UDim.new(0, 6)
layout.Wraps = true
layout.Parent = bar

for i, name in ORDER do
	local button = label({ Class = "TextButton", Size = UDim2.fromOffset(92, 42), Text = LABEL[name] or name, TextSize = 16, Parent = bar })
	button.LayoutOrder = i
	button.Activated:Connect(function()
		demo = false
		play(name)
	end)
	buttons[name] = button
end
local all = label({ Class = "TextButton", Size = UDim2.fromOffset(92, 42), Text = "Play all", TextSize = 16, Parent = bar })
all.LayoutOrder = #ORDER + 1
all.Activated:Connect(function()
	demo, demoIndex = true, 1
	play(ORDER[1])
end)

play("Idle")

RunService.PreRender:Connect(function(dt)
	local clip = clips[current]
	clock += dt
	travelled += clip.speed * dt
	local finish = if clip.loop then HOLD[current] else clip.length + HOLD[current]
	if clock > finish then
		if demo then
			demoIndex = demoIndex % #ORDER + 1
			play(ORDER[demoIndex])
		elseif not clip.loop and current ~= "Death" then
			play("Idle")
		end
	end

	local target = Alien.sample(current, clock)
	if fade < 1 and fadeFrom then
		fade = math.min(1, fade + dt / 0.2)
		target = Alien.blend(fadeFrom, target, fade)
	end
	pose = target
	-- on a slow computer the shape updates less often instead of dragging the frame rate down
	rest -= dt
	if rest <= 0 then
		local began = os.clock()
		Alien.deform(pose)
		mesh:BatchSetValues(vertices, Alien.positions)
		mesh:BatchSetValues(normals, Alien.normals)
		local cost = os.clock() - began
		rest = if cost > 0.008 then math.min(cost, 0.05) else 0
	end
	part.CFrame = placeFor(current, clock) * CFrame.new(Alien.centre)

	local m = clips.Attack1.markers
	weak.Visible = current == "Attack1" and clock > m.WeakPointOpen and clock < m.WeakPointClosed
end)
