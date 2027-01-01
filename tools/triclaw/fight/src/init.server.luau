-- The alien's brain. Runs on the server: it hunts, attacks, climbs walls, takes damage and dies.
-- TriclawClient, inside this script, plays the animations in every player's own game.
--
-- Any weapon that damages a Humanoid works on it. The Humanoid is in the model's Hitbox.
-- While the mouth is open in Attack1, any damage kills it at once.

local CONFIG = {
	Health = 500,
	InstantKillWhenMouthOpen = true,
	RespawnSeconds = 15, -- after the body disappears; 0 = never comes back

	SightRange = 90, -- starts hunting a player this close
	GiveUpRange = 130, -- stops hunting a player this far away
	LeashRange = 200, -- never goes further than this from where you placed it

	WalkSpeed = 8,
	SprintSpeed = 22,

	ClawDamage = 20, -- Attack2
	StabDamage = 30, -- Attack3
	PounceDamage = 45, -- Attack1
	ClawCooldown = 1, -- seconds between close attacks
	PounceCooldown = 8,
	WallCooldown = 16,
}

-- Seconds into each animation. These match the clips, so only change them if you change a clip.
local CLIP = {
	Attack1 = { length = 3.7, open = 0.45, launch = 2.10, hit = 2.70, close = 2.75 },
	Attack2 = { length = 1.4, swing = 0.47, hit = 0.60 },
	Attack3 = { length = 1.75, swing = 0.59, hit = 0.74 },
	Latch = { length = 1.9, launch = 0.40, hit = 0.84 },
	Death = { length = 3.6 },
}
local GROUND_SPEED = { Walk = 6.9, Sprint = 26.3 }

local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local model = script.Parent
local part = model:FindFirstChildWhichIsA("MeshPart", true)
assert(part, "[Triclaw] put this script inside the Triclaw model")

local preview = model:FindFirstChild("Preview")
if preview then
	preview:Destroy()
end

-- body ------------------------------------------------------------------------------------

-- "feet" is the point on the ground under the alien, looking the way it faces.
local rootBone = part:FindFirstChild("Root", true)
local bodyBone = rootBone.Body
local bulbFrame = rootBone.CFrame * bodyBone.CFrame * bodyBone.Bulb.CFrame
local petal = (bulbFrame * bodyBone.Bulb.Petal_Front_1.CFrame).Position - bulbFrame.Position
local feetInPart = CFrame.lookAt(rootBone.CFrame.Position, rootBone.CFrame.Position + Vector3.new(petal.X, 0, petal.Z))
local partFromFeet = feetInPart:Inverse()
local scale = bodyBone.CFrame.Position.Magnitude / 4.45

local function flat(v)
	return Vector3.new(v.X, 0, v.Z)
end

local function facing(at, direction)
	return CFrame.lookAt(at, at + flat(direction))
end

local start = part.CFrame * feetInPart
local home = facing(start.Position, start.LookVector)
local frame = home

part.CanCollide = false
part.CanQuery = false
part.CanTouch = false

local hitbox = Instance.new("Model")
hitbox.Name = "Hitbox"
local function hitPart(name, shape, size)
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = shape
	p.Size = size * scale
	p.Transparency = 1
	p.Anchored = true
	p.CanCollide = false
	p.Parent = hitbox
	return p
end
local bodyBox = hitPart("Body", Enum.PartType.Block, Vector3.new(7, 8, 7))
local weakPoint = hitPart("WeakPoint", Enum.PartType.Ball, Vector3.new(6, 6, 6))
weakPoint.CanQuery = false
weakPoint.CanTouch = false

local humanoid
local function newLife()
	if humanoid then
		humanoid:Destroy() -- a Humanoid that died cannot be trusted to live again
	end
	humanoid = Instance.new("Humanoid")
	humanoid.EvaluateStateMachine = false -- only used for health
	humanoid.RequiresNeck = false
	humanoid.BreakJointsOnDeath = false
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	humanoid.MaxHealth = CONFIG.Health
	humanoid.Health = CONFIG.Health
	humanoid.Parent = hitbox
end
newLife()
hitbox.Parent = model

-- Constraints, not CFrame changes, so Roblox smooths the movement on every player's screen.
local grip = Instance.new("Attachment")
grip.Name = "Grip"
grip.Parent = part
local mover = Instance.new("AlignPosition")
mover.Mode = Enum.PositionAlignmentMode.OneAttachment
mover.Attachment0 = grip
mover.MaxForce = math.huge
mover.MaxVelocity = math.huge
mover.Responsiveness = 200
mover.Parent = part
local turner = Instance.new("AlignOrientation")
turner.Mode = Enum.OrientationAlignmentMode.OneAttachment
turner.Attachment0 = grip
turner.MaxTorque = math.huge
turner.MaxAngularVelocity = math.huge
turner.Responsiveness = 200
turner.Parent = part

local function applyFrame()
	local target = frame * partFromFeet
	mover.Position = target.Position
	turner.CFrame = target
	bodyBox.CFrame = frame * CFrame.new(0, 5 * scale, 0)
	weakPoint.CFrame = frame * CFrame.new(0, 5.8 * scale, -1.5 * scale)
end
applyFrame()
part.Anchored = false
part:SetNetworkOwner(nil)

-- animation -------------------------------------------------------------------------------

local serial = 0
local function animate(clip, pace)
	model:SetAttribute("Pace", pace or 1)
	serial += 1
	model:SetAttribute("Clip", clip)
	model:SetAttribute("Serial", serial)
end

-- looking around --------------------------------------------------------------------------

local rays = RaycastParams.new()
rays.FilterType = Enum.RaycastFilterType.Exclude
rays.RespectCanCollide = true
rays.IgnoreWater = true

local function refreshRays()
	local ignore = { model }
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(ignore, player.Character)
		end
	end
	rays.FilterDescendantsInstances = ignore
end

local function groundAt(position)
	local hit = workspace:Raycast(position + Vector3.new(0, 8 * scale, 0), Vector3.new(0, -24 * scale, 0), rays)
	return hit and hit.Position
end

local function clearBetween(a, b)
	return workspace:Raycast(a, b - a, rays) == nil
end

-- Same, but wide enough for the whole alien.
local function roomBetween(a, b)
	local way = flat(b - a)
	if way.Magnitude < 0.1 then
		return true
	end
	local side = way.Unit:Cross(Vector3.yAxis) * 3.5 * scale
	return clearBetween(a, b) and clearBetween(a + side, b + side) and clearBetween(a - side, b - side)
end

local function bodyOf(player)
	local character = player.Character
	local human = character and character:FindFirstChildWhichIsA("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if human and root and human.Health > 0 then
		return root, human
	end
	return nil
end

local target = nil -- a Player

local function targetRoot()
	return target and target.Parent and bodyOf(target)
end

local function pickTarget()
	local root = targetRoot()
	if root and (root.Position - frame.Position).Magnitude < CONFIG.GiveUpRange and (root.Position - home.Position).Magnitude < CONFIG.LeashRange then
		return
	end
	target = nil
	local nearest = CONFIG.SightRange
	for _, player in Players:GetPlayers() do
		local body = bodyOf(player)
		if body and (body.Position - home.Position).Magnitude < CONFIG.LeashRange then
			local distance = (body.Position - frame.Position).Magnitude
			if distance < nearest then
				nearest, target = distance, player
			end
		end
	end
end

-- moving ----------------------------------------------------------------------------------

local function turnTowards(position, degreesPerSecond, dt)
	local want = flat(position - frame.Position)
	if want.Magnitude < 0.1 then
		return 0
	end
	local look = flat(frame.LookVector).Unit
	want = want.Unit
	local angle = math.atan2(look:Cross(want).Y, look:Dot(want))
	local most = math.rad(degreesPerSecond) * dt
	frame = CFrame.new(frame.Position) * CFrame.Angles(0, math.clamp(angle, -most, most), 0) * frame.Rotation
	return math.deg(math.abs(angle))
end

local waypoints, waypointIndex, pathAge, pathBusy = nil, 1, math.huge, false

local function findPath(destination)
	if pathBusy or pathAge < 0.7 then
		return
	end
	pathBusy, pathAge = true, 0
	local from = frame.Position
	task.spawn(function()
		local path = PathfindingService:CreatePath({ AgentRadius = 4.5 * scale, AgentHeight = 9 * scale, AgentCanJump = false })
		local ok = pcall(function()
			path:ComputeAsync(from, destination)
		end)
		if ok and path.Status == Enum.PathStatus.Success then
			waypoints, waypointIndex = path:GetWaypoints(), 2
		else
			waypoints = nil
		end
		pathBusy = false
	end)
end

-- Feels for walls all round and slides away from any that are too close.
local function keepClear(dt)
	local chest = frame.Position + Vector3.new(0, 4 * scale, 0)
	local room, push = 3.5 * scale, Vector3.zero
	for i = 0, 7 do
		local way = CFrame.Angles(0, math.rad(i * 45), 0).LookVector
		local hit = workspace:Raycast(chest, way * room, rays)
		if hit then
			push -= way * (room - (hit.Position - chest).Magnitude)
		end
	end
	local most = 30 * dt
	if push.Magnitude > most then
		push = push.Unit * most
	end
	frame += push
end

-- One step towards a place. Returns false when something is in the way.
local function moveTo(destination, speed, dt)
	pathAge += dt
	local chest = Vector3.new(0, 4 * scale, 0)
	local aim = destination
	if roomBetween(frame.Position + chest, Vector3.new(destination.X, frame.Position.Y, destination.Z) + chest) then
		waypoints = nil
	else
		findPath(destination)
		while waypoints and waypoints[waypointIndex] and flat(waypoints[waypointIndex].Position - frame.Position).Magnitude < 4 * scale do
			waypointIndex += 1
		end
		if waypoints and waypoints[waypointIndex] then
			aim = waypoints[waypointIndex].Position
		end
	end
	keepClear(dt)
	local off = turnTowards(aim, 200, dt)
	local look = flat(frame.LookVector).Unit
	local step = look * speed * dt * math.clamp(1.3 - off / 70, 0.1, 1)
	if workspace:Raycast(frame.Position + chest, look * 4 * scale + step, rays) then
		return false
	end
	local ground = groundAt(frame.Position + step)
	if not ground then
		return false -- a cliff
	end
	local climb = math.clamp(ground.Y - frame.Position.Y, -40 * dt, 40 * dt)
	frame += step + Vector3.new(0, climb, 0)
	return true
end

-- hurting players -------------------------------------------------------------------------

local function strike(centre, radius, damage)
	for _, player in Players:GetPlayers() do
		local root, human = bodyOf(player)
		if root then
			local away = root.Position - centre
			if flat(away).Magnitude < radius * scale and math.abs(away.Y) < 7 * scale and clearBetween(frame.Position + Vector3.new(0, 5 * scale, 0), root.Position) then
				human:TakeDamage(damage)
			end
		end
	end
end

-- walls -----------------------------------------------------------------------------------

-- Finds a wall close by that is flat, tall and wide enough to cling to.
local function findWall()
	local eye = frame.Position + Vector3.new(0, 7 * scale, 0)
	local best, bestDistance
	for i = 0, 11 do
		local way = CFrame.Angles(0, math.rad(i * 30), 0).LookVector
		local hit = workspace:Raycast(eye, way * 22 * scale, rays)
		if hit and math.abs(hit.Normal.Y) < 0.1 then
			local into = -flat(hit.Normal).Unit
			local across = into:Cross(Vector3.yAxis)
			local depth = (hit.Position - eye):Dot(into)
			local good = depth > 7 * scale and (not best or depth < bestDistance)
			for _, corner in { { -5, -4 }, { 5, -4 }, { -5, 5 }, { 5, 5 } } do
				local from = eye + (across * corner[1] + Vector3.new(0, corner[2], 0)) * scale
				local check = good and workspace:Raycast(from, into * (depth + 2 * scale), rays)
				good = check and check.Normal:Dot(hit.Normal) > 0.98 and math.abs((check.Position - from):Dot(into) - depth) < 0.5 * scale
			end
			if good then
				best, bestDistance = { into = into, face = eye + into * depth }, depth
			end
		end
	end
	return best, bestDistance
end

-- states ----------------------------------------------------------------------------------

local state, clock = "Idle", 0
local cool = { claw = 0, pounce = 3, wall = 6 }
local wanderTo, pauseLeft = nil, 2
local wall, leapFrom, leapTo, struck
local stuckFor = 0
local nextClaw = "Attack2"

local function enter(name, clip, pace)
	state, clock, struck = name, 0, false
	animate(clip or name, pace)
end

local gait
local function go(newGait, speed)
	local pace = math.floor(speed / (GROUND_SPEED[newGait] * scale) * 20 + 0.5) / 20
	if gait ~= newGait or model:GetAttribute("Pace") ~= pace then
		if gait ~= newGait then
			animate(newGait, pace)
		else
			model:SetAttribute("Pace", pace)
		end
		gait = newGait
	end
end

local function rest()
	gait = nil
	enter("Idle")
end

local function ease(a, b, t)
	local k = math.clamp((t - a) / (b - a), 0, 1)
	return k * k * (3 - 2 * k)
end

-- Where a pounce comes down: just short of the player, on solid ground, never inside a wall.
local function landing()
	local root = targetRoot()
	local from = flat(frame.Position)
	local direction, distance = flat(frame.LookVector), 0
	if root and flat(root.Position - frame.Position).Magnitude > 1 then
		local way = flat(root.Position - frame.Position)
		direction, distance = way.Unit, math.clamp(way.Magnitude - 4 * scale, 0, 34 * scale)
	elseif wall then
		direction, distance = -wall.into, 12 * scale
	end
	local chest = frame.Position + Vector3.new(0, 4 * scale, 0)
	if wall then
		-- always comes down clear of the wall it jumps from, even if the player is under or behind it
		local out = -wall.into
		local way = direction * distance
		way += out * math.max(0, 7 * scale - way:Dot(out))
		direction, distance = way.Unit, way.Magnitude
		chest = frame.Position + out * 0.5
	end
	direction = direction.Unit
	local side = direction:Cross(Vector3.yAxis) * 3 * scale
	local reach = distance
	for _, offset in { Vector3.zero, side, -side } do
		local block = workspace:Raycast(chest + offset, direction * (reach + 5 * scale), rays)
		if block then
			distance = math.clamp((block.Position - chest - offset):Dot(direction) - 5 * scale, 0, distance)
		end
	end
	local lowest = if wall then wall.ground else frame.Position.Y
	while true do
		local spot = from + direction * distance
		local height = if root then math.max(lowest, root.Position.Y - 3) else lowest
		local ground = groundAt(Vector3.new(spot.X, height, spot.Z))
		if ground then
			return facing(ground, direction)
		elseif distance <= 0 then
			return facing(Vector3.new(from.X, lowest, from.Z), direction)
		end
		distance = math.max(0, distance - 4 * scale)
	end
end

local function pounce()
	gait = nil
	leapFrom, leapTo = nil, nil
	enter("Pounce", "Attack1")
end

local update = {}

function update.Idle(dt)
	if target then
		enter("Chase", "Idle")
		return
	end
	pauseLeft -= dt
	if pauseLeft <= 0 then
		local angle, far = math.random() * math.pi * 2, 8 + math.random() * 17
		wanderTo = home.Position + Vector3.new(math.cos(angle) * far, 0, math.sin(angle) * far) * scale
		if flat(wanderTo - frame.Position).Magnitude > 6 * scale then
			gait = nil
			state, clock = "Wander", 0
		end
	end
end

function update.Wander(dt)
	if target then
		state, clock = "Chase", 0
		return
	end
	go("Walk", CONFIG.WalkSpeed)
	local there = flat(wanderTo - frame.Position).Magnitude < 3 * scale
	if there or not moveTo(wanderTo, CONFIG.WalkSpeed, dt) and clock > 1.5 or clock > 40 then
		pauseLeft = 2 + math.random() * 4
		rest()
	end
end

local sprinting = false
function update.Chase(dt)
	local root = targetRoot()
	if not root then
		pauseLeft = 2
		rest()
		return
	end
	local gap = flat(root.Position - frame.Position)
	local distance = gap.Magnitude / scale
	local off = if distance > 0.1 then math.deg(math.acos(math.clamp(gap.Unit:Dot(flat(frame.LookVector).Unit), -1, 1))) else 0
	local chest = frame.Position + Vector3.new(0, 5 * scale, 0)
	local sees = clearBetween(chest, root.Position)
	local level = math.abs(root.Position.Y - 3 - frame.Position.Y) < 9 * scale

	if cool.pounce <= 0 and distance < 34 and off < 25 and sees and level then
		pounce()
		return
	end
	if distance < 9 and (sees or not level) then
		turnTowards(root.Position, 200, dt)
		if level and cool.claw <= 0 and off < 35 then
			gait = nil
			nextClaw = if nextClaw == "Attack2" then "Attack3" else "Attack2"
			enter(nextClaw)
		elseif gait ~= "Idle" then
			gait = "Idle"
			animate("Idle")
		end
		return
	end
	if cool.wall <= 0 and distance > 12 and distance < 60 then
		cool.wall = 1.5 -- looks again soon if there is nothing to climb
		wall = findWall()
		if wall then
			gait, stuckFor = nil, 0
			state, clock = "ToWall", 0
			return
		end
	end

	sprinting = distance > (if sprinting then 11 else 16)
	local speed = if sprinting then CONFIG.SprintSpeed else CONFIG.WalkSpeed
	stuckFor = if moveTo(root.Position, speed, dt) then math.max(0, stuckFor - dt) else math.min(0.6, stuckFor + dt)
	if stuckFor < 0.3 then
		go(if sprinting then "Sprint" else "Walk", speed)
	elseif gait ~= "Idle" then
		gait = "Idle"
		animate("Idle")
	end
end

-- runs up to the wall, then jumps on it
function update.ToWall(dt)
	local spot = wall.face - wall.into * 8 * scale
	local away = flat(spot - frame.Position)
	if away.Magnitude > 1.5 * scale then
		go("Sprint", CONFIG.SprintSpeed)
		local look = flat(spot - frame.Position).Unit
		local step = math.min(CONFIG.SprintSpeed * dt, away.Magnitude)
		turnTowards(spot, 400, dt)
		local ground = groundAt(frame.Position + look * step)
		if ground and clock < 3 then
			frame += look * step + Vector3.new(0, math.clamp(ground.Y - frame.Position.Y, -40 * dt, 40 * dt), 0)
			keepClear(dt)
		else
			wall = nil
			state, clock = "Chase", 0
		end
	elseif turnTowards(wall.face, 400, dt) < 4 then
		gait = nil
		leapFrom = facing(frame.Position, wall.into)
		wall.ground = frame.Position.Y
		wall.depth = (wall.face - frame.Position):Dot(wall.into)
		enter("Latch")
	end
end

function update.Latch()
	local t = CLIP.Latch
	local k = ease(t.launch - 0.02, t.hit, clock)
	frame = leapFrom
		* CFrame.new(0, (7 * k + 1.2 * math.sin(math.pi * k)) * scale, -wall.depth * k)
		* CFrame.Angles(math.pi / 2 * ease(t.launch + 0.04, t.hit - 0.02, clock), 0, 0)
	if clock > t.length + 0.4 then
		pounce()
	end
end

-- Attack1: roars with its mouth open, then leaps at the player. Also how it jumps off a wall.
function update.Pounce(dt)
	local t = CLIP.Attack1
	local open = clock > t.open and clock < t.close
	weakPoint.CanQuery, weakPoint.CanTouch = open, open
	local root = targetRoot()
	if clock < t.launch then
		if root and not wall then
			turnTowards(root.Position, 120, dt) -- aims until it jumps; after that you can dodge
		end
		return
	end
	if not leapTo then
		leapFrom, leapTo = frame, landing()
	end
	local k = ease(t.launch - 0.02, t.hit + 0.04, clock)
	local at = leapFrom.Position:Lerp(leapTo.Position, k) + Vector3.new(0, (if wall then 3 else 0) * scale * math.sin(math.pi * k), 0)
	frame = CFrame.new(at) * leapFrom.Rotation:Lerp(leapTo.Rotation, math.min(1, k * 1.25))
	if clock >= t.hit and not struck then
		struck = true
		strike((leapTo * CFrame.new(0, 3 * scale, -4 * scale)).Position, 6.5, CONFIG.PounceDamage)
	end
	if clock > t.length then
		frame = leapTo
		if wall then
			cool.wall = CONFIG.WallCooldown
			wall = nil
		end
		cool.pounce = CONFIG.PounceCooldown
		state, clock = "Chase", 0
	end
end

local function claws(name, damage)
	return function(dt)
		local t = CLIP[name]
		local root = targetRoot()
		if root and clock < t.swing then
			turnTowards(root.Position, 120, dt)
		end
		if clock >= t.hit and not struck then
			struck = true
			strike((frame * CFrame.new(0, 3 * scale, -5 * scale)).Position, 6, damage)
		end
		if clock > t.length then
			cool.claw = CONFIG.ClawCooldown
			state, clock = "Chase", 0
		end
	end
end
update.Attack2 = claws("Attack2", CONFIG.ClawDamage)
update.Attack3 = claws("Attack3", CONFIG.StabDamage)

function update.Dead(dt)
	local ground = leapTo -- falls to the floor if it was killed in the air or on a wall
	local k = math.min(1, clock / 0.5)
	frame = CFrame.new(leapFrom.Position:Lerp(ground.Position, k * k)) * leapFrom.Rotation:Lerp(ground.Rotation, k)
	if clock > CLIP.Death.length + 4 then
		part.Transparency = 1
		if CONFIG.RespawnSeconds <= 0 then
			model:Destroy()
			return
		end
		state, clock = "Gone", 0
	end
end

function update.Gone()
	frame = home
	if clock > CONFIG.RespawnSeconds then
		part.Transparency = 0
		target, wall, pauseLeft = nil, nil, 2
		cool.claw, cool.pounce, cool.wall = 0, 3, 6
		newLife()
		bodyBox.CanQuery, bodyBox.CanTouch = true, true
		rest()
	end
end

-- health ----------------------------------------------------------------------------------

local lastHealth = humanoid.Health
local function checkHealth()
	local health = humanoid.Health
	local hurt = health < lastHealth
	lastHealth = health
	if state == "Dead" or state == "Gone" then
		return
	end
	local mouthOpen = state == "Pounce" and clock > CLIP.Attack1.open and clock < CLIP.Attack1.close
	if hurt and mouthOpen and CONFIG.InstantKillWhenMouthOpen then
		humanoid.Health = 0
		health, lastHealth = 0, 0
	end
	if health <= 0 then
		local direction = if wall then -wall.into else flat(frame.LookVector)
		local below = if wall and wall.ground then Vector3.new(frame.Position.X, wall.ground, frame.Position.Z) - wall.into * 6 * scale else frame.Position
		local ground = groundAt(below) or Vector3.new(frame.Position.X, home.Position.Y, frame.Position.Z)
		leapFrom, leapTo = frame, facing(ground, if direction.Magnitude > 0.1 then direction else home.LookVector)
		wall, gait = nil, nil
		for _, box in { bodyBox, weakPoint } do
			box.CanQuery, box.CanTouch = false, false
		end
		enter("Dead", "Death")
	end
end

-- main loop -------------------------------------------------------------------------------

local lookAgain = 0
animate("Idle")
local connection
connection = RunService.Heartbeat:Connect(function(dt)
	dt = math.min(dt, 0.1)
	clock += dt
	for name in cool do
		cool[name] -= dt
	end
	checkHealth()
	lookAgain -= dt
	if lookAgain <= 0 then
		lookAgain = 0.3
		refreshRays()
		if state == "Idle" or state == "Wander" or state == "Chase" then
			pickTarget()
		end
	end
	update[state](dt)
	if not model.Parent then
		connection:Disconnect()
		return
	end
	if state ~= "Pounce" then
		weakPoint.CanQuery, weakPoint.CanTouch = false, false
	end
	applyFrame()
end)
