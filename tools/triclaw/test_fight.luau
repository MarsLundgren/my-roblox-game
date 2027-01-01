-- lune run tools/triclaw/test_fight.luau
-- Runs the real server script in a small made-up world (floor, walls, one player) and checks every frame.
-- It stands in for Roblox's raycasts, pathfinding and Heartbeat; it is not Roblox Studio.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local V, CF = roblox.Vector3, roblox.CFrame
local source = fs.readFile("tools/triclaw/fight/src/init.server.luau")
local bytes = fs.readFile("assets/triclaw/Triclaw.rbxm")
local DT = 1 / 60

pcall(roblox.implementMethod, "BasePart", "SetNetworkOwner", function() end)

local function newWorld(options)
	local world = { boxes = options.boxes or {}, t = 0, log = {}, hits = {} }
	table.insert(world.boxes, { V.new(-400, -10, -400), V.new(400, 0, 400) })
	local model = roblox.deserializeModel(bytes)[1]
	for _, name in { "Preview", "TriclawAI" } do
		local old = model:FindFirstChild(name)
		if old then
			old:Destroy()
		end
	end
	local script = roblox.Instance.new("Script")
	script.Name = "TriclawAI"
	script.Parent = model
	local root = roblox.Instance.new("Folder")
	model.Parent = root
	world.model = model

	local function raycast(_, from, way)
		local best, normal = 1, nil
		for _, b in world.boxes do
			local near, far, axis, sign = -math.huge, math.huge, nil, 0
			for _, a in { "X", "Y", "Z" } do
				local o, d, lo, hi = from[a], way[a], b[1][a], b[2][a]
				if math.abs(d) < 1e-9 then
					if o < lo or o > hi then
						near = math.huge
					end
				else
					local t1, t2 = (lo - o) / d, (hi - o) / d
					if t1 > t2 then
						t1, t2 = t2, t1
					end
					if t1 > near then
						near, axis, sign = t1, a, -math.sign(d)
					end
					far = math.min(far, t2)
				end
			end
			if near <= far and near >= 0 and near <= best then
				best, normal = near, V.new(axis == "X" and sign or 0, axis == "Y" and sign or 0, axis == "Z" and sign or 0)
			end
		end
		return normal and { Position = from + way * best, Normal = normal } or nil
	end

	-- the player: a character table with just what the script reads
	local human = { Health = 100 }
	local body = { Position = options.player or V.new(0, 3, -60) }
	function human:TakeDamage(n)
		human.Health = math.max(0, human.Health - n)
		table.insert(world.hits, { t = world.t, n = n, clip = model:GetAttribute("Clip") })
	end
	local character = {
		FindFirstChildWhichIsA = function() return human end,
		FindFirstChild = function() return body end,
	}
	local player = { Character = character, Parent = true }
	world.human, world.body = human, body

	local function pathTo(from, goal) -- breadth-first search on a 2-stud grid, 4.5 studs clear of walls
		local function key(x, z) return x * 10000 + z end
		local function free(x, z)
			for _, b in world.boxes do
				if b[2].Y > 4 and x * 2 > b[1].X - 4.5 and x * 2 < b[2].X + 4.5 and z * 2 > b[1].Z - 4.5 and z * 2 < b[2].Z + 4.5 then
					return false
				end
			end
			return true
		end
		local sx, sz = math.round(from.X / 2), math.round(from.Z / 2)
		local gx, gz = math.round(goal.X / 2), math.round(goal.Z / 2)
		local queue, came, i = { { sx, sz } }, { [key(sx, sz)] = false }, 1
		while queue[i] do
			local c = queue[i]
			if math.abs(c[1] - gx) + math.abs(c[2] - gz) <= 1 then
				local out = {}
				while c do
					table.insert(out, 1, { Position = V.new(c[1] * 2, 0, c[2] * 2) })
					c = came[key(c[1], c[2])]
				end
				return out
			end
			for _, d in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
				local x, z = c[1] + d[1], c[2] + d[2]
				if came[key(x, z)] == nil and math.abs(x) < 70 and math.abs(z) < 70 and free(x, z) then
					came[key(x, z)] = c
					table.insert(queue, { x, z })
				end
			end
			i += 1
		end
		return nil
	end

	local beat
	local services = {
		RunService = { Heartbeat = { Connect = function(_, f) beat = f return { Disconnect = function() beat = nil end } end } },
		Players = { GetPlayers = function() return if options.nobody then {} else { player } end },
		PathfindingService = { CreatePath = function()
			local path = { Status = "none" }
			function path:ComputeAsync(a, b)
				path.points = pathTo(a, b)
				path.Status = if path.points then roblox.Enum.PathStatus.Success else roblox.Enum.PathStatus.NoPath
			end
			function path:GetWaypoints() return path.points end
			return path
		end },
	}
	luau.load(luau.compile(options.edit and options.edit(source) or source), {
		debugName = "TriclawAI",
		injectGlobals = true,
		environment = {
			task = { spawn = function(f) f() end }, script = script, CFrame = CF, Vector3 = V, Instance = roblox.Instance, Enum = roblox.Enum,
			RaycastParams = { new = function() return {} end },
			workspace = { Raycast = raycast },
			game = { GetService = function(_, name) return services[name] end },
		},
	})()
	local part = model:FindFirstChildWhichIsA("MeshPart")
	local feet = CF.new(part:FindFirstChild("Root", true).CFrame.Position)
	local last
	function world.frame()
		return part.AlignOrientation.CFrame.Rotation + part.AlignPosition.Position, feet
	end
	function world.feet()
		local f = world.frame()
		return f * feet
	end
	function world.clip() return model:GetAttribute("Clip") end
	function world.health() return model.Hitbox.Humanoid.Health end
	function world.hurt(n) model.Hitbox.Humanoid.Health = math.max(0, world.health() - n) end
	-- runs until seconds pass or stop() says so, checking the alien on every frame
	function world.run(seconds, each)
		for _ = 1, math.floor(seconds / DT) do
			world.t += DT
			if beat then beat(DT) end
			if not model.Parent then return "gone" end
			local now, clip = world.feet(), world.clip()
			if #world.log == 0 or world.log[#world.log].serial ~= model:GetAttribute("Serial") then
				local before = world.log[#world.log]
				assert(not before or model:GetAttribute("Serial") == before.serial + 1, "two animations in one frame")
				table.insert(world.log, { clip = clip, t = world.t, serial = model:GetAttribute("Serial") })
			end
			assert(now.Position == now.Position, "position is not a number")
			local moved = last and (now.Position - last.Position).Magnitude or 0
			if part.Transparency == 0 and not world.justBack then
				assert(moved < 1.6, `jumped {moved} studs in one frame during {clip} at {world.t}`)
			end
			world.justBack = part.Transparency == 1
			assert(now.Position.Y > -0.05, `sank to {now.Position.Y} during {clip}`)
			if (clip == "Walk" or clip == "Sprint" or clip == "Idle") and part.Transparency == 0 then
				assert(now.UpVector.Y > 0.999, `tilted while in {clip} at {world.t}`)
			end
			for i, b in world.boxes do
				local p = now.Position + now.UpVector * 4
				if b[2].Y > 4 then
					assert(not (p.X > b[1].X - 1 and p.X < b[2].X + 1 and p.Z > b[1].Z - 1 and p.Z < b[2].Z + 1 and p.Y < b[2].Y), `inside wall {i} during {clip} at {world.t}`)
				end
			end
			last = now
			if each and each(now, clip) then return true end
		end
		return false
	end
	function world.saw(name)
		for _, e in world.log do if e.clip == name then return true end end
		return false
	end
	return world
end

local passed, failed = 0, 0
local function test(name, f)
	local ok, err = pcall(f)
	if ok then passed += 1 else failed += 1 end
	print(if ok then "PASS" else "FAIL", name, if ok then (err or "") else tostring(err))
end
local function wall(x1, z1, x2, z2, h) return { V.new(x1, 0, z1), V.new(x2, h or 30, z2) } end
local function near(w) local d = w.body.Position - w.feet().Position return V.new(d.X, 0, d.Z).Magnitude end

test("wanders near home when nobody is there", function()
	local w = newWorld({ nobody = true })
	local home, far = w.feet().Position, 0
	w.run(120, function(now) far = math.max(far, (now.Position - home).Magnitude) end)
	assert(w.saw("Walk") and not w.saw("Sprint") and far > 4 and far < 32, far)
	return string.format("furthest %.0f studs", far)
end)

test("sees, chases and kills a player who stands still, with every ground attack", function()
	local w = newWorld({ player = V.new(20, 3, -70) })
	w.human.Health = 400
	w.run(60, function() return w.human.Health <= 0 end)
	assert(w.human.Health <= 0, `player still has {w.human.Health}`)
	for _, c in { "Sprint", "Attack1", "Attack2", "Attack3" } do assert(w.saw(c), "never used " .. c) end
	local d = {} for _, h in w.hits do d[h.clip] = h.n end
	assert(d.Attack1 == 45 and d.Attack2 == 20 and d.Attack3 == 30)
	w.run(5)
	assert(w.clip() == "Idle" or w.clip() == "Walk", "should calm down")
	return string.format("%d hits in %.0f s", #w.hits, w.t)
end)

test("ignores a player who is too far away", function()
	local w = newWorld({ player = V.new(0, 3, -120) })
	w.run(20)
	assert(not w.saw("Sprint") and #w.hits == 0)
end)

test("a pounce misses a player who dodges after it jumps", function()
	local w = newWorld({ player = V.new(0, 3, -28) })
	w.run(20, function() return w.clip() == "Attack1" end)
	assert(w.clip() == "Attack1")
	w.run(2.2)
	local before = #w.hits
	w.body.Position += V.new(14, 0, 0)
	w.run(1.2)
	assert(w.clip() == "Attack1" and #w.hits == before, "hit anyway")
end)

test("any damage with the mouth open kills it; the same damage before does not", function()
	local w = newWorld({ player = V.new(0, 3, -28) })
	w.hurt(10) w.run(0.1)
	assert(w.health() == 490)
	w.run(20, function() return w.clip() == "Attack1" end)
	w.run(0.2) w.hurt(10) w.run(0.05)
	assert(w.health() == 480, "mouth is still shut at 0.2 s")
	w.run(0.8) w.hurt(1) w.run(0.1)
	assert(w.health() == 0 and w.clip() == "Death")
	local hits = #w.hits
	w.run(6)
	assert(#w.hits == hits, "hurt someone while dead")
end)

test("dies from normal damage, disappears and comes back healthy at home", function()
	local w = newWorld({ nobody = true })
	local home = w.feet().Position
	w.run(12) w.hurt(500) w.run(0.1)
	assert(w.clip() == "Death")
	local part = w.model:FindFirstChildWhichIsA("MeshPart")
	w.run(8) assert(part.Transparency == 1)
	w.run(15.2) assert(part.Transparency == 0 and w.health() == 500 and w.clip() == "Idle")
	assert((w.feet().Position - home).Magnitude < 1)
	w.run(10)
end)

test("RespawnSeconds = 0 removes it for good", function()
	local w = newWorld({ nobody = true, edit = function(s) return (s:gsub("RespawnSeconds = 15", "RespawnSeconds = 0")) end })
	w.hurt(999)
	assert(w.run(10) == "gone")
end)

local function climbSoon(s) return (s:gsub("wall = 6", "wall = 0", 1)) end

test("climbs a wall, clings with its feet on it, then pounces at the player", function()
	local w = newWorld({ player = V.new(0, 3, -40), boxes = { wall(-30, 18, 30, 22) }, edit = climbSoon })
	w.human.Health = 1e6
	local clung, height
	w.run(60, function(now, clip)
		w.body.Position = V.new(now.Position.X, 3, math.max(-80, now.Position.Z - 40)) -- keeps its distance
		if clip == "Latch" and now.UpVector.Y < 0.01 then
			clung, height = now, now.Position.Y
		end
		return clung and clip ~= "Latch" and clip ~= "Attack1"
	end)
	assert(clung, "never climbed")
	assert(clung.UpVector.Z < -0.999 and math.abs(clung.Position.Z - 18) < 0.05 and math.abs(height - 7) < 0.1, tostring(clung))
	w.run(3)
	return string.format("%.1f studs up", height)
end)

test("falls to the floor when killed on a wall", function()
	local w = newWorld({ player = V.new(0, 3, -40), boxes = { wall(-30, 18, 30, 22) }, edit = climbSoon })
	w.human.Health = 1e6
	w.run(60, function(now, clip)
		w.body.Position = V.new(now.Position.X, 3, math.max(-80, now.Position.Z - 40))
		return clip == "Latch" and now.UpVector.Y < 0.01
	end)
	assert(w.clip() == "Latch")
	w.hurt(9999) w.run(2)
	assert(w.clip() == "Death" and math.abs(w.feet().Position.Y) < 0.05 and w.feet().UpVector.Y > 0.999)
end)

test("finds its way around a wall to the player", function()
	local w = newWorld({ player = V.new(0, 3, -50), boxes = { wall(-30, -27, 30, -23) } })
	w.human.Health = 100
	w.run(60, function() return #w.hits > 0 end)
	assert(#w.hits > 0, `never reached the player, {near(w)} away`)
	return string.format("first hit after %.0f s", w.t)
end)

test("does not hit through a wall", function()
	local w = newWorld({ player = V.new(0, 3, -8), boxes = { wall(-60, -6, 60, -5), wall(-60, -40, 60, -39), wall(-61, -40, -60, -5), wall(60, -40, 61, -5) } })
	w.run(40)
	assert(#w.hits == 0, "hit through the wall")
end)

test("waits calmly under a player on a tall roof", function()
	local w = newWorld({ player = V.new(0, 43, -50) })
	w.run(30)
	assert(#w.hits == 0 and #w.log < 25, `{#w.log} animation changes`)
end)

test("ten minutes against a player who runs around among walls", function()
	local w = newWorld({ player = V.new(0, 3, -50), boxes = { wall(-40, -30, -10, -26), wall(15, 10, 19, 50), wall(-50, 30, -20, 34), wall(30, -50, 34, -20) } })
	local count, goal = {}, V.new(0, 3, -50)
	w.run(600, function(_, clip)
		if (goal - w.body.Position).Magnitude < 1 then goal = V.new(math.random(-55, 55), 3, math.random(-55, 55)) end
		w.body.Position += (goal - w.body.Position).Unit * 16 * DT
		w.human.Health = 100
	end)
	for _, e in w.log do count[e.clip] = (count[e.clip] or 0) + 1 end
	assert((count.Idle or 0) < 150, `twitches: {count.Idle} idles`)
	assert((count.Latch or 0) > 0 and (count.Attack1 or 0) > 0, "never used its leaps")
	local out = {} for c, n in count do table.insert(out, `{c} {n}`) end
	table.sort(out)
	return table.concat(out, ", ") .. `; {#w.hits} hits`
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then require("@lune/process").exit(1) end
