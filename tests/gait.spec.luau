-- Gait planner + leg IK integration on analytic terrain. Checks that planted
-- feet stay where they were put (no sliding), the feet alternate, never leave
-- the ground together, and every solved leg actually reaches its foot (no
-- floating / overstretching) for each movement mode, reversing, turning on the
-- spot, a slope and a step.
return function(t)
	local LegIK = t.require("ReplicatedStorage.Walker.Sim.LegIK")
	local GaitPlanner = t.require("ReplicatedStorage.Walker.Sim.GaitPlanner")
	local Config = t.require("ReplicatedStorage.Walker.Config")
	local Manifest = t.require("ReplicatedStorage.Walker.Rig.RigManifest")

	local rigs = { Left = LegIK.BuildRig("Left"), Right = LegIK.BuildRig("Right") }

	-- Ground height functions -> probe implementations.
	local function makeProbe(height, normal)
		return function(origin, dir)
			if dir.Y >= 0 then
				return nil
			end
			-- march down the ray to find the surface (analytic terrain, small steps)
			local steps = 400
			for i = 0, steps do
				local p = origin + dir * (i / steps)
				if p.Y <= height(p.X, p.Z) then
					local surface = Vector3.new(p.X, height(p.X, p.Z), p.Z)
					return { Position = surface, Normal = normal(p.X, p.Z), Material = Enum.Material.Grass }
				end
			end
			return nil
		end
	end

	local flat = makeProbe(function()
		return 0
	end, function()
		return Vector3.yAxis
	end)

	local slopeAngle = math.rad(18)
	local slope = makeProbe(function(_, z)
		return math.max(0, -z) * math.tan(slopeAngle)
	end, function(_, z)
		if -z > 0 then
			return Vector3.new(0, math.cos(slopeAngle), math.sin(slopeAngle))
		end
		return Vector3.yAxis
	end)

	local step = makeProbe(function(_, z)
		return if z < -30 then 1.5 else 0
	end, function()
		return Vector3.yAxis
	end)

	local function simulate(opts)
		local mode = Config.Movement.Modes[opts.Mode or "Standard"]
		local planner = GaitPlanner.new(Manifest.Anchors.LeftSole, Manifest.Anchors.RightSole, opts.Probe or flat)
		local params = {
			StepLength = mode.StepLength,
			StepHeight = mode.StepHeight,
			StepDuration = mode.StepDuration,
			Asymmetry = opts.Asymmetry or 0,
			MaxStepUp = Config.Movement.MaxStepUp,
			MaxSlope = Config.Movement.MaxSlopeAngle,
		}
		local speed = (opts.SpeedScale or 1) * mode.Speed
		local hipDrop = mode.HipDrop * math.min(1, math.abs(opts.SpeedScale or 1))
		local pos = Vector3.zero
		local yaw = 0
		local now = 0
		local stats = { MaxErr = 0, MaxExtraDrop = 0, Steps = 0, Slide = 0, BothAirborne = false, Alternations = 0, LastSide = nil }
		local lastPlanted = {}
		for i = 1, 60 * (opts.Seconds or 5) do
			local dt = 1 / 60
			now += dt
			yaw += (opts.TurnRate or 0) * dt
			local forward = CFrame.Angles(0, yaw, 0).LookVector
			local v = forward * speed
			pos += v * dt
			local groundY = (opts.GroundAt or function()
				return 0
			end)(pos)
			local frame = CFrame.new(pos.X, groundY, pos.Z) * CFrame.Angles(0, yaw, 0)
			local events = planner:Update(dt, { Frame = frame, Velocity = v, Airborne = false, Locked = false, Params = params, Now = now })
			for _, e in events do
				stats.Steps += 1
				if stats.LastSide and stats.LastSide ~= e.Side then
					stats.Alternations += 1
				end
				stats.LastSide = e.Side
			end
			if planner.Feet.Left.Swinging and planner.Feet.Right.Swinging then
				stats.BothAirborne = true
			end
			for side, foot in planner.Feet do
				if not foot.Swinging then
					if lastPlanted[side] and lastPlanted[side].Planted == foot.Planted then
						stats.Slide = math.max(stats.Slide, (foot.Position - foot.Planted).Magnitude)
					end
					lastPlanted[side] = { Planted = foot.Planted }
				end
			end
			if i > 60 then
				-- Solve both legs like the animator does (shared hull, reach compensation).
				local targets = {}
				for side, foot in planner.Feet do
					targets[side] = frame:PointToObjectSpace(foot.Position + Vector3.new(0, rigs[side].AnkleHeight, 0))
				end
				local sols, extra = LegIK.SolveLegs(rigs, targets, Vector3.new(0, -hipDrop, 0), 2.5)
				stats.MaxExtraDrop = math.max(stats.MaxExtraDrop, extra)
				for side, sol in sols do
					stats.MaxErr = math.max(stats.MaxErr, (sol.Ankle - targets[side]).Magnitude)
				end
			end
		end
		return stats
	end

	for _, modeName in Config.Movement.ModeOrder do
		t.test(modeName .. " gait on flat ground keeps every foot reachable and planted", function()
			local s = simulate({ Mode = modeName })
			t.truthy(s.MaxErr < 0.05, "max IK error " .. s.MaxErr)
			t.truthy(s.MaxExtraDrop < 0.05, "flat ground needs no reach compensation, used " .. s.MaxExtraDrop)
			t.eq(s.Slide, 0, "planted feet must not slide")
			t.falsy(s.BothAirborne, "both feet off the ground")
			t.truthy(s.Steps >= 8, "steps " .. s.Steps)
			t.truthy(s.Alternations >= s.Steps - 2, "feet alternate")
		end)
	end

	t.test("reversing keeps feet reachable", function()
		local s = simulate({ Mode = "Standard", SpeedScale = -Config.Movement.ReverseSpeedMultiplier })
		t.truthy(s.MaxErr < 0.05, "max IK error " .. s.MaxErr)
		t.truthy(s.Steps >= 4)
	end)

	t.test("turning on the spot re-steps the feet", function()
		local s = simulate({ Mode = "Standard", SpeedScale = 0, TurnRate = math.rad(85), Seconds = 4 })
		t.truthy(s.Steps >= 4, "steps " .. s.Steps)
		t.truthy(s.MaxErr < 0.3, "max IK error " .. s.MaxErr)
		t.falsy(s.BothAirborne)
	end)

	t.test("walking up an 18 degree slope keeps feet reachable", function()
		local s = simulate({
			Mode = "Walk",
			Probe = slope,
			Seconds = 6,
			GroundAt = function(p)
				return math.max(0, -p.Z) * math.tan(slopeAngle)
			end,
		})
		t.truthy(s.MaxErr < 0.05, "max IK error " .. s.MaxErr)
		t.truthy(s.MaxExtraDrop < 1.0, "hull lowered by " .. s.MaxExtraDrop)
		t.eq(s.Slide, 0)
	end)

	t.test("climbing a 1.5 stud step keeps feet reachable", function()
		local s = simulate({
			Mode = "Walk",
			Probe = step,
			Seconds = 8,
			GroundAt = function(p)
				return if p.Z < -32 then 1.5 else 0
			end,
		})
		t.truthy(s.MaxErr < 0.05, "max IK error " .. s.MaxErr)
		t.eq(s.Slide, 0)
	end)

	t.test("a ledge taller than MaxStepUp is never stepped onto", function()
		local wall = makeProbe(function(_, z)
			return if z < -10 then Config.Movement.MaxStepUp + 3 else 0
		end, function()
			return Vector3.yAxis
		end)
		local planner = GaitPlanner.new(Manifest.Anchors.LeftSole, Manifest.Anchors.RightSole, wall)
		local mode = Config.Movement.Modes.Walk
		local params = { StepLength = mode.StepLength, StepHeight = mode.StepHeight, StepDuration = mode.StepDuration, Asymmetry = 0, MaxStepUp = Config.Movement.MaxStepUp, MaxSlope = Config.Movement.MaxSlopeAngle }
		local pos = Vector3.zero
		local now = 0
		for _ = 1, 60 * 3 do
			now += 1 / 60
			pos += Vector3.new(0, 0, -mode.Speed / 60)
			planner:Update(1 / 60, { Frame = CFrame.new(pos), Velocity = Vector3.new(0, 0, -mode.Speed), Airborne = false, Locked = false, Params = params, Now = now })
			for _, foot in planner.Feet do
				t.truthy(foot.Planted.Y < 0.01, "foot planted on top of the ledge")
			end
		end
	end)
end
