-- Shared simulation model tests: shield, heat, engine, target lock,
-- customization, settings and experience.
return function(t)
	local Config = t.require("ReplicatedStorage.Walker.Config")
	local ShieldModel = t.require("ReplicatedStorage.Walker.Sim.ShieldModel")
	local HeatModel = t.require("ReplicatedStorage.Walker.Sim.HeatModel")
	local EngineModel = t.require("ReplicatedStorage.Walker.Sim.EngineModel")
	local TargetLock = t.require("ReplicatedStorage.Walker.Sim.TargetLock")
	local Customization = t.require("ReplicatedStorage.Walker.Sim.Customization")
	local SettingsSchema = t.require("ReplicatedStorage.Walker.Sim.SettingsSchema")
	local Experience = t.require("ReplicatedStorage.Walker.Sim.Experience")

	local function mods(overrides)
		local m = { Capacity = 1, Recharge = 1, Failed = false, Allowed = true }
		for k, v in overrides or {} do
			m[k] = v
		end
		return m
	end

	-- Shield -----------------------------------------------------------------

	t.test("shield activates, drains and depletes into a cooldown", function()
		local s = ShieldModel.new()
		local ok = ShieldModel.SetActive(s, mods(), true, 0)
		t.truthy(ok)
		local now = 0
		local event
		for _ = 1, 2000 do
			now += 0.1
			event = ShieldModel.Step(s, mods(), 0.1, now, function()
				return 1
			end)
			if event then
				break
			end
		end
		t.eq(event, "Depleted")
		t.falsy(s.Active)
		t.eq(s.Energy, 0)
		local can, reason = ShieldModel.CanActivate(s, mods(), now + 0.1)
		t.falsy(can)
		t.eq(reason, "SHIELD RECHARGING")
	end)

	t.test("shield absorbs damage and passes the rest through", function()
		local s = ShieldModel.new()
		ShieldModel.SetActive(s, mods(), true, 0)
		local pass, absorbed = ShieldModel.Absorb(s, mods(), 30, 1)
		t.eq(pass, 0)
		t.eq(absorbed, 30)
		t.near(s.Energy, Config.Shield.MaxEnergy - 30, 1e-9)
		local pass2, absorbed2, depleted = ShieldModel.Absorb(s, mods(), 500, 2)
		t.near(absorbed2, Config.Shield.MaxEnergy - 30, 1e-9)
		t.near(pass2, 500 - absorbed2, 1e-9)
		t.truthy(depleted)
		t.falsy(s.Active)
	end)

	t.test("inactive shield does not absorb", function()
		local s = ShieldModel.new()
		local pass, absorbed = ShieldModel.Absorb(s, mods(), 40, 0)
		t.eq(pass, 40)
		t.eq(absorbed, 0)
	end)

	t.test("failed generator refuses activation and drops an active shield", function()
		local s = ShieldModel.new()
		local ok, reason = ShieldModel.SetActive(s, mods({ Failed = true }), true, 0)
		t.falsy(ok)
		t.eq(reason, "SHIELD GENERATOR FAILURE")
		ShieldModel.SetActive(s, mods(), true, 0)
		local event = ShieldModel.Step(s, mods({ Failed = true, Capacity = 0, Recharge = 0 }), 0.1, 1)
		t.eq(event, "Failed")
		t.falsy(s.Active)
	end)

	t.test("damaged generator lowers capacity and regenerates more slowly", function()
		local s = ShieldModel.new()
		s.Energy = 0
		ShieldModel.Step(s, mods({ Capacity = 0.5, Recharge = 0.5 }), 1, 10)
		t.near(s.Energy, Config.Shield.RegenPerSecond * 0.5, 1e-9)
		for i = 1, 100 do
			ShieldModel.Step(s, mods({ Capacity = 0.5, Recharge = 0.5 }), 1, 10 + i)
		end
		t.near(s.Energy, Config.Shield.MaxEnergy * 0.5, 1e-9, "capped at reduced capacity")
	end)

	t.test("shield is not allowed when the op mode forbids it", function()
		local s = ShieldModel.new()
		local ok = ShieldModel.SetActive(s, mods({ Allowed = false }), true, 0)
		t.falsy(ok)
		ShieldModel.SetActive(s, mods(), true, 0)
		ShieldModel.Step(s, mods({ Allowed = false }), 0.1, 1)
		t.falsy(s.Active, "deactivated when no longer allowed")
	end)

	-- Heat -------------------------------------------------------------------

	t.test("weapon overheats and locks out until it cools to the recovery level", function()
		local h = HeatModel.new()
		local shots = 0
		local overheated = false
		while not overheated and shots < 100 do
			t.truthy(HeatModel.CanFire(h))
			overheated = HeatModel.AddShot(h, 1)
			shots += 1
		end
		t.truthy(overheated)
		t.eq(shots, math.ceil(Config.Weapon.OverheatThreshold / Config.Weapon.HeatPerShot - 1e-9))
		t.falsy(HeatModel.CanFire(h))
		local recovered = false
		local elapsed = 0
		while not recovered do
			recovered = HeatModel.Step(h, 0.05)
			elapsed += 0.05
		end
		t.truthy(h.Heat <= Config.Weapon.OverheatRecover + 1e-9)
		t.truthy(HeatModel.CanFire(h))
		t.near(elapsed, (Config.Weapon.OverheatThreshold - Config.Weapon.OverheatRecover) / Config.Weapon.CoolRate, 0.06)
	end)

	-- Engine -----------------------------------------------------------------

	t.test("engine warms towards its load temperature and cools when off", function()
		local e = EngineModel.new()
		local inputs = { Running = true, Demand = 1, Performance = 1, HeatMultiplier = 1, ExtraHeat = 0 }
		for _ = 1, 600 do
			EngineModel.Step(e, inputs, 0.1)
		end
		t.near(e.Temp, Config.Engine.MaxLoadTemp, 0.5)
		t.falsy(EngineModel.IsOverheating(e))
		t.truthy(e.Power > 0.95)
		inputs.Running = false
		for _ = 1, 2000 do
			EngineModel.Step(e, inputs, 0.1)
		end
		t.near(e.Temp, Config.Engine.AmbientTemp, 1)
	end)

	t.test("damaged engine runs hotter and can overheat under load", function()
		local e = EngineModel.new()
		local inputs = { Running = true, Demand = 1, Performance = 0.6, HeatMultiplier = 2.2, ExtraHeat = 0 }
		for _ = 1, 600 do
			EngineModel.Step(e, inputs, 0.1)
		end
		t.truthy(EngineModel.IsOverheating(e), "temp " .. e.Temp)
		t.near(EngineModel.SpeedDerate(e), Config.Engine.OverheatDerate, 1e-9)
		t.truthy(e.Power < 0.6)
	end)

	t.test("startup stage lookup walks the 8 startup stages in order", function()
		local stages = Config.Engine.StartupStages
		t.eq(#stages, 8)
		local lastIndex = 0
		for i, stage in stages do
			local current, index, finished = EngineModel.StageAt(stages, stage.At + 0.01)
			t.eq(current.Key, stage.Key)
			t.eq(index, i)
			t.truthy(index > lastIndex)
			lastIndex = index
			t.falsy(finished)
		end
		local _, _, finished = EngineModel.StageAt(stages, EngineModel.StartupDuration() + 0.01)
		t.truthy(finished)
		t.eq(#Config.Engine.ShutdownStages, 6)
	end)

	-- Target lock ------------------------------------------------------------

	local params = { AcquireTime = 0.35, LockTime = 1.4, LostGrace = 0.6, LostDisplayTime = 1.2 }

	local function run(lock, seconds, input)
		local stages = {}
		local steps = math.floor(seconds / 0.05 + 0.5)
		for _ = 1, steps do
			local changed = lock:Update(0.05, input)
			if changed then
				table.insert(stages, changed)
			end
		end
		return stages
	end

	t.test("lock progresses through every stage to Locked", function()
		local lock = TargetLock.new(params)
		local input = { Candidate = "T1", CandidateInCone = true, LockHeld = false, Available = true }
		t.eq(lock:Update(0.05, input), "Detected")
		input.LockHeld = true
		local stages = run(lock, 2.2, input)
		t.eq(table.concat(stages, ","), "Acquiring,Locking,Locked")
		t.eq(lock.LockProgress, 1)
		t.eq(lock.Target, "T1")
	end)

	t.test("lock survives a short excursion but is lost after the grace period", function()
		local lock = TargetLock.new(params)
		local input = { Candidate = "T1", CandidateInCone = true, LockHeld = true, Available = true }
		run(lock, 2.2, input)
		t.eq(lock.Stage, "Locked")
		input.CandidateInCone = false
		run(lock, 0.4, input)
		t.eq(lock.Stage, "Locked", "inside grace")
		input.CandidateInCone = true
		run(lock, 0.1, input)
		input.CandidateInCone = false
		local stages = run(lock, 0.8, input)
		t.eq(stages[1], "Lost")
		t.eq(lock.Target, nil)
	end)

	t.test("releasing the lock button cancels without a lost warning", function()
		local lock = TargetLock.new(params)
		local input = { Candidate = "T1", CandidateInCone = true, LockHeld = true, Available = true }
		run(lock, 0.6, input)
		t.eq(lock.Stage, "Locking")
		input.LockHeld = false
		t.eq(lock:Update(0.05, input), "Detected")
	end)

	t.test("losing the targeting system breaks the lock", function()
		local lock = TargetLock.new(params)
		local input = { Candidate = "T1", CandidateInCone = true, LockHeld = true, Available = true }
		run(lock, 2.2, input)
		input.Available = false
		t.eq(lock:Update(0.05, input), "Lost")
		local stages = run(lock, 1.5, input)
		t.eq(stages[1], "None")
	end)

	-- Customization ----------------------------------------------------------

	t.test("every preset validates and round-trips through Encode/Decode", function()
		for _, name in Customization.PresetOrder do
			if name ~= "Custom" then
				local sel = Customization.FromPreset(name)
				local clean = Customization.Validate(sel)
				t.truthy(clean, name)
				local decoded = Customization.Decode(Customization.Encode(sel))
				t.truthy(decoded, name .. " decode")
				t.eq(decoded.Primary, sel.Primary)
				t.eq(decoded.Marking, sel.Marking)
				t.eq(#decoded.Attachments, #sel.Attachments)
				t.truthy(#sel.Attachments <= Config.Customization.MaxAttachments)
			end
		end
		t.eq(#Customization.PresetOrder, 7)
	end)

	t.test("customization validation rejects manipulated selections", function()
		local base = Customization.Default()
		local function with(k, v)
			local c = table.clone(base)
			c.Attachments = table.clone(base.Attachments)
			c[k] = v
			return c
		end
		t.falsy(Customization.Validate(with("Primary", 0)))
		t.falsy(Customization.Validate(with("Primary", 1.5)))
		t.falsy(Customization.Validate(with("Primary", #Config.Customization.ArmorPalette + 1)))
		t.falsy(Customization.Validate(with("Light", 0 / 0)))
		t.falsy(Customization.Validate(with("Marking", "Skull")))
		t.falsy(Customization.Validate(with("Attachments", { "SensorMast", "SideLamps", "ArmorSkirts", "PowerCells" })))
		t.falsy(Customization.Validate(with("Attachments", { "JetPack" })))
		t.falsy(Customization.Validate("nope"))
		local dup = Customization.Validate(with("Attachments", { "SensorMast", "SensorMast" }))
		t.eq(#dup.Attachments, 1, "duplicates collapse")
		t.eq(Customization.Validate(with("Preset", "Bogus")).Preset, "Custom")
	end)

	-- Settings ---------------------------------------------------------------

	t.test("settings sanitizer clamps, snaps and drops unknown keys", function()
		local s = SettingsSchema.Sanitize({
			MouseSensitivity = 99,
			CameraDistance = 22.4,
			UIScale = 0.1,
			PreferCockpitCamera = "yes",
			MasterVolume = 0 / 0,
			GodMode = true,
		})
		t.eq(s.MouseSensitivity, 3)
		t.eq(s.CameraDistance, 22)
		t.eq(s.UIScale, 0.7)
		t.eq(s.PreferCockpitCamera, false)
		t.eq(s.MasterVolume, 0.8)
		t.eq(s.GodMode, nil)
		local keep = SettingsSchema.Sanitize({ CameraHeight = "x" }, { CameraHeight = 12 })
		t.eq(keep.CameraHeight, 12, "falls back to the previous value")
	end)

	-- Experience -------------------------------------------------------------

	t.test("experience levels are monotonic and consistent with totals", function()
		t.eq(Experience.FromXP(0).Level, 1)
		local need1 = Experience.Requirement(1)
		t.eq(Experience.FromXP(need1 - 1).Level, 1)
		t.eq(Experience.FromXP(need1).Level, 2)
		for level = 2, 20 do
			local p = Experience.FromXP(Experience.TotalFor(level))
			t.eq(p.Level, level)
			t.eq(p.IntoLevel, 0)
		end
		local max = Experience.FromXP(1e12)
		t.eq(max.Level, Config.Progression.MaxLevel)
		t.truthy(max.Max)
	end)
end
