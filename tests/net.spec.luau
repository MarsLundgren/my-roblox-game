-- Networking / anti-abuse: Guard validators, token buckets (clock injected),
-- router argument validation and notice de-duplication.
return function(t)
	local Guard = t.require("ReplicatedStorage.Walker.Net.Guard")
	local RateLimiter = t.require("ReplicatedStorage.Walker.Net.RateLimiter")
	local RouterRules = t.require("ServerScriptService.WalkerServer.Services.Data.RouterRules")
	local Config = t.require("ReplicatedStorage.Walker.Config")

	local function fakeClock(start: number?)
		local now = start or 0
		return function()
			return now
		end, function(dt: number)
			now += dt
		end
	end

	t.test("Guard rejects non-finite and out-of-range numbers", function()
		t.eq(Guard.Number(5, 0, 10), 5)
		t.eq(Guard.Number(11, 0, 10), nil)
		t.eq(Guard.Number(0 / 0, -1e9, 1e9), nil)
		t.eq(Guard.Number(math.huge, -math.huge, math.huge), nil)
		t.eq(Guard.Number("5", 0, 10), nil)
		t.falsy(Guard.IsFiniteNumber(-math.huge))
	end)

	t.test("Guard strings, tables, indices and vectors", function()
		t.eq(Guard.String("abc", 3), "abc")
		t.eq(Guard.String("abcd", 3), nil)
		t.eq(Guard.String("", 3), nil)
		t.eq(Guard.String("\255\254", 8), nil, "invalid utf8")
		t.eq(Guard.String(5, 3), nil)
		local small = { a = 1 }
		t.eq(Guard.Table(small, 2), small)
		t.eq(Guard.Table({ 1, 2, 3 }, 2), nil)
		t.eq(Guard.Index(3, 5), 3)
		t.eq(Guard.Index(2.5, 5), nil)
		t.eq(Guard.Index(0, 5), nil)
		t.eq(Guard.Vector3(Vector3.new(1, 2, 3)), Vector3.new(1, 2, 3))
		t.eq(Guard.Vector3(Vector3.new(0 / 0, 0, 0)), nil)
		t.eq(Guard.Vector3(Vector3.new(2e6, 0, 0)), nil)
		t.eq(Guard.Vector3({ X = 1, Y = 2, Z = 3 }), nil)
		t.eq(Guard.OneOf("Fast", Config.Movement.ModeOrder), "Fast")
		t.eq(Guard.OneOf("Ludicrous", Config.Movement.ModeOrder), nil)
	end)

	t.test("Guard designation text is upper-cased, trimmed and restricted", function()
		t.eq(Guard.DesignationText(" at-rt 7 ", 24), "AT-RT 7")
		t.eq(Guard.DesignationText("LIGHT RECON / MK.2", 32), "LIGHT RECON / MK.2")
		t.eq(Guard.DesignationText("<font>", 24), nil)
		t.eq(Guard.DesignationText("   ", 24), nil)
		t.eq(Guard.DesignationText(string.rep("A", 25), 24), nil)
	end)

	t.test("token bucket bursts, refills and isolates owners", function()
		local clock, advance = fakeClock(0)
		local limiter = RateLimiter.new(3, 2, clock)
		t.truthy(limiter:Consume("p1", "cmd"))
		t.truthy(limiter:Consume("p1", "cmd"))
		t.truthy(limiter:Consume("p1", "cmd"))
		t.falsy(limiter:Consume("p1", "cmd"), "burst exhausted")
		t.truthy(limiter:Consume("p2", "cmd"), "other player unaffected")
		t.truthy(limiter:Consume("p1", "other"), "other bucket unaffected")
		advance(0.5) -- +1 token
		t.truthy(limiter:Consume("p1", "cmd"))
		t.falsy(limiter:Consume("p1", "cmd"))
		advance(100)
		for _ = 1, 3 do
			t.truthy(limiter:Consume("p1", "cmd"))
		end
		t.falsy(limiter:Consume("p1", "cmd"), "refill capped at capacity")
		limiter:Forget("p1")
		t.eq(limiter.Buckets.p1, nil, "forget clears buckets")
		t.truthy(limiter:Consume("p1", "cmd"))
		t.throws(function()
			RateLimiter.new(0, 1, clock)
		end)
	end)

	t.test("fire bucket allows the fire rate and refuses spam", function()
		local capacity, refill = RouterRules.FireBucket()
		local clock, advance = fakeClock(0)
		local limiter = RateLimiter.new(capacity, refill, clock)
		-- holding the trigger for 10 s at the weapon's fire rate is never refused
		for _ = 1, math.floor(10 / Config.Weapon.FireInterval) do
			advance(Config.Weapon.FireInterval)
			t.truthy(limiter:Consume("p", "Fire"))
		end
		-- a spam burst of 100 commands in one frame is mostly refused
		local accepted = 0
		for _ = 1, 100 do
			if limiter:Consume("p", "Fire") then
				accepted += 1
			end
		end
		t.truthy(accepted <= capacity, "spam accepted " .. accepted)
		local aimCapacity, aimRefill = RouterRules.AimBucket()
		t.truthy(aimRefill > Config.Network.AimSendRate and aimCapacity >= Config.Network.AimSendRate)
	end)

	t.test("command validation accepts the documented commands", function()
		local call = RouterRules.ValidateCommand("w1", "Engine", { On = true })
		t.truthy(call)
		t.eq(call.WalkerId, "w1")
		t.eq(call.Args.On, true)
		t.truthy(RouterRules.ValidateCommand("w1", "MoveMode", { Mode = "Fast" }))
		t.truthy(RouterRules.ValidateCommand("w1", "Jump", nil), "nil args allowed for argument-less commands")
		t.truthy(RouterRules.ValidateCommand("w1", "Scan", {}))
		t.truthy(RouterRules.ValidateCommand("w1", "OpMode", { Mode = "Recon" }))
		t.truthy(RouterRules.ValidateCommand("w1", "Repair", { Component = "LeftLeg" }))
		t.truthy(RouterRules.ValidateCommand("w1", "LockAchieved", { TargetId = "target-3" }))
		local fire = RouterRules.ValidateCommand("w1", "Fire", { AimPoint = Vector3.new(1, 2, 3), LockTargetId = "t1", Damage = 9999 })
		t.truthy(fire)
		t.eq(fire.Args.AimPoint, Vector3.new(1, 2, 3))
		t.eq(fire.Args.LockTargetId, "t1")
		t.eq(fire.Args.Damage, nil, "undocumented fields dropped")
		t.truthy(RouterRules.ValidateCommand("w1", "Fire", { AimPoint = Vector3.new(1, 2, 3) }), "lock optional")
		for _, name in RouterRules.Commands do
			t.truthy(RouterRules.IsCommand(name))
		end
	end)

	t.test("command validation refuses malformed calls", function()
		local function refused(walkerId, command, args, expected)
			local call, reason = RouterRules.ValidateCommand(walkerId, command, args)
			t.eq(call, nil, tostring(command))
			t.eq(reason, expected, tostring(command))
		end
		refused(nil, "Jump", {}, "INVALID WALKER")
		refused(5, "Jump", {}, "INVALID WALKER")
		refused(string.rep("w", 65), "Jump", {}, "INVALID WALKER")
		refused("w1", "SetHealth", {}, "UNKNOWN COMMAND")
		refused("w1", 7, {}, "UNKNOWN COMMAND")
		refused("w1", "Engine", "on", "INVALID ARGUMENTS")
		refused("w1", "Engine", {}, "INVALID ARGUMENTS")
		refused("w1", "Engine", { On = "true" }, "INVALID ARGUMENTS")
		refused("w1", "MoveMode", { Mode = "Teleport" }, "INVALID ARGUMENTS")
		refused("w1", "OpMode", { Mode = "GodMode" }, "INVALID ARGUMENTS")
		refused("w1", "Repair", { Component = "Everything" }, "INVALID ARGUMENTS")
		refused("w1", "Fire", { AimPoint = Vector3.new(0 / 0, 0, 0) }, "INVALID ARGUMENTS")
		refused("w1", "Fire", { AimPoint = "here" }, "INVALID ARGUMENTS")
		refused("w1", "Fire", { AimPoint = Vector3.new(1, 1, 1), LockTargetId = 12 }, "INVALID ARGUMENTS")
		refused("w1", "LockAchieved", {}, "INVALID ARGUMENTS")
		local big = {}
		for i = 1, RouterRules.MaxArgKeys + 1 do
			big["k" .. i] = i
		end
		big.On = true
		refused("w1", "Engine", big, "INVALID ARGUMENTS")
	end)

	t.test("aim validation", function()
		local id, yaw, pitch = RouterRules.ValidateAim("w1", 0.2, -0.1)
		t.eq(id, "w1")
		t.near(yaw, 0.2, 1e-9)
		t.near(pitch, -0.1, 1e-9)
		t.eq((RouterRules.ValidateAim("w1", 0 / 0, 0)), nil)
		t.eq((RouterRules.ValidateAim("w1", 0, math.huge)), nil)
		t.eq((RouterRules.ValidateAim("w1", 100, 0)), nil)
		t.eq((RouterRules.ValidateAim(nil, 0, 0)), nil)
		t.eq((RouterRules.ValidateAim("w1", "0", 0)), nil)
	end)

	t.test("request validation", function()
		t.truthy(RouterRules.ValidateRequest("GetProfile", nil))
		t.truthy(RouterRules.ValidateRequest("Lessons", {}))
		local deploy = RouterRules.ValidateRequest("Deploy", { PadId = "pad-1" })
		t.eq(deploy.Args.PadId, "pad-1")
		t.eq(RouterRules.ValidateRequest("Deploy", {}).Args.PadId, nil)
		local _, padReason = RouterRules.ValidateRequest("Deploy", { PadId = 5 })
		t.eq(padReason, "INVALID PAD")
		local _, unknown = RouterRules.ValidateRequest("GiveXP", {})
		t.eq(unknown, "UNKNOWN REQUEST")
		local _, sel = RouterRules.ValidateRequest("ApplyCustomization", { Selection = "red" })
		t.eq(sel, "INVALID SELECTION")
		t.truthy(RouterRules.ValidateRequest("ApplyCustomization", { Selection = { Primary = 1 } }))
		local _, settings = RouterRules.ValidateRequest("SaveSettings", {})
		t.eq(settings, "INVALID SETTINGS")
		local designation = RouterRules.ValidateRequest("SetDesignation", { Designation = " scout-2 ", Classification = "light recon" })
		t.eq(designation.Args.Designation, "SCOUT-2")
		t.eq(designation.Args.Classification, "LIGHT RECON")
		t.eq(designation.Args.WalkerId, nil, "nil walker = default designation")
		local _, bad = RouterRules.ValidateRequest("SetDesignation", { Designation = "<b>x</b>", Classification = "A" })
		t.eq(bad, "INVALID DESIGNATION")
		local _, long = RouterRules.ValidateRequest("SetDesignation", { Designation = "A", Classification = string.rep("B", Config.Identity.MaxClassificationLength + 1) })
		t.eq(long, "INVALID CLASSIFICATION")
		local _, args = RouterRules.ValidateRequest("Store", 42)
		t.eq(args, "INVALID ARGUMENTS")
	end)

	t.test("identical notices are suppressed inside the window", function()
		local clock, advance = fakeClock(0)
		local gate = RouterRules.NoticeGate(1, clock)
		t.truthy(gate:Allow("p", "ENGINE OFFLINE"))
		t.falsy(gate:Allow("p", "ENGINE OFFLINE"))
		t.truthy(gate:Allow("q", "ENGINE OFFLINE"), "per player")
		t.truthy(gate:Allow("p", "WEAPON JAMMED"), "different text passes")
		t.truthy(gate:Allow("p", "ENGINE OFFLINE"), "text changed in between")
		advance(0.5)
		t.falsy(gate:Allow("p", "ENGINE OFFLINE"))
		advance(1)
		t.truthy(gate:Allow("p", "ENGINE OFFLINE"), "after the window")
		gate:Forget("p")
		t.eq(gate.Last.p, nil)
	end)
end
