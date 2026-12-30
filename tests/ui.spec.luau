-- UI view-model tests: Format helpers, Flight/Status (status texts, button
-- enable rules, emergency list) and Flight/Geometry (headings, radar, scope,
-- off-screen arrows, resolution fitting). Snapshots are built from real
-- attributes on a Lune Instance and read through WalkerQuery.Snapshot, the
-- same path the interfaces use in game.
return function(t)
	-- Client modules follow the WaitForChild require convention; Lune's
	-- Instance has no WaitForChild, so map it to FindFirstChild for loading.
	pcall(function()
		t.roblox.implementMethod("Instance", "WaitForChild", function(self, name)
			return self:FindFirstChild(name)
		end)
	end)

	local UI = "StarterPlayer.StarterPlayerScripts.WalkerClient.Ui."
	local Format = t.require(UI .. "Format")
	local Status = t.require(UI .. "Flight.Status")
	local Geometry = t.require(UI .. "Flight.Geometry")
	local Config = t.require("ReplicatedStorage.Walker.Config")
	local Attributes = t.require("ReplicatedStorage.Walker.Attributes")
	local WalkerQuery = t.require("ReplicatedStorage.Walker.Util.WalkerQuery")
	local ComponentModel = t.require("ReplicatedStorage.Walker.Sim.ComponentModel")

	local NOW = 1000

	-- Builds a walker snapshot from attributes (healthy, running, Combat mode by default).
	local function walker(attrs, health)
		local model = t.roblox.Instance.new("Model")
		model:SetAttribute(Attributes.WalkerId, "W1")
		for _, c in Config.Components.Order do
			local max = Config.Components.MaxHealth[c]
			model:SetAttribute(Attributes.Health(c), if health and health[c] then health[c] else max)
			model:SetAttribute(Attributes.HealthMax(c), max)
		end
		local defaults = {
			[Attributes.PowerState] = "OPERATIONAL",
			[Attributes.MotionState] = "IDLE",
			[Attributes.OpMode] = "Combat",
			[Attributes.MoveMode] = "Standard",
			[Attributes.EngineTemp] = 70,
			[Attributes.ShieldEnergy] = 100,
			[Attributes.ShieldMax] = 100,
			[Attributes.Heat] = 0,
		}
		for k, v in defaults do
			model:SetAttribute(k, v)
		end
		for k, v in attrs or {} do
			model:SetAttribute(k, v)
		end
		return WalkerQuery.Snapshot(model)
	end

	local CTX = { CameraMode = "External", MenuOpen = false, DiagnosticsOpen = false }

	------------------------------------------------------------------------
	-- Format
	------------------------------------------------------------------------

	t.test("format numbers", function()
		t.eq(Format.Percent(0.874), "87%")
		t.eq(Format.Percent(0 / 0), "0%")
		t.eq(Format.Percent(2), "100%")
		t.eq(Format.Speed(12.345), "12.3")
		t.eq(Format.Speed(-3), "0.0")
		t.eq(Format.Temp(84.6), "85°C")
		t.eq(Format.Distance(245.4), "245 ST")
		t.eq(Format.Distance(1234), "1.2K ST")
		t.eq(Format.Seconds(1.44), "1.4s")
		t.eq(Format.Seconds(12.1), "13s")
		t.eq(Format.Seconds(-2), "0.0s")
		t.eq(Format.Clock(125), "02:05")
		t.eq(Format.Clock(3725), "1:02:05")
		t.eq(Format.Health(183.6, 320), "184/320")
		t.eq(Format.SignedDegrees(12.4), "+12°")
		t.eq(Format.SignedDegrees(-4), "-4°")
	end)

	t.test("format headings and cardinals", function()
		t.eq(Format.Heading(45), "045")
		t.eq(Format.Heading(359.6), "000")
		t.eq(Format.Heading(-90), "270")
		t.eq(Format.Cardinal(0), "N")
		t.eq(Format.Cardinal(44), "NE")
		t.eq(Format.Cardinal(90), "E")
		t.eq(Format.Cardinal(200), "S")
		t.eq(Format.Cardinal(350), "N")
		t.eq(Format.Cardinal(-90), "W")
	end)

	t.test("format labels", function()
		t.eq(Format.StateLabel("SHUTTING_DOWN"), "SHUTTING DOWN")
		t.eq(Format.ModeShort("Standard"), "STD")
		t.eq(Format.ModeLabel("Fast"), "FAST")
		t.eq(Format.OpModeLabel("Recon"), "RECONNAISSANCE")
		t.eq(Format.ComponentLabel("ShieldGenerator"), "SHIELD GENERATOR")
		t.eq(Format.Trim("ABCDEFGHIJ", 6), "ABCD..")
		t.eq(Format.Trim("ABC", 6), "ABC")
		t.eq(Format.KeyName(Enum.KeyCode.LeftShift), "SHIFT")
		t.eq(Format.KeyName(Enum.KeyCode.E), "E")
		t.eq(Format.KeyName(Enum.KeyCode.Space), "SPACE")
		t.eq(Format.KeyName(Enum.UserInputType.MouseButton1), "LMB")
		t.eq(Format.KeyName(nil), "")
	end)

	t.test("lock stage text", function()
		t.eq(Format.LockStage("None", 0), "NO TARGET")
		t.eq(Format.LockStage("Detected", 0), "TARGET DETECTED")
		t.eq(Format.LockStage("Acquiring", 0.1), "ACQUIRING")
		t.eq(Format.LockStage("Locking", 0.456), "LOCKING 45%")
		t.eq(Format.LockStage("Locking", 1.7), "LOCKING 100%")
		t.eq(Format.LockStage("Locked", 1), "TARGET LOCKED")
		t.eq(Format.LockStage("Lost", 0), "LOCK LOST")
		t.eq(Format.LockStage("garbage", 0), "NO TARGET")
	end)

	t.test("sequence stage labels come from Config", function()
		t.eq(Format.SequenceLabel("STARTING", "Screens"), Config.Engine.StartupStages[2].Label)
		t.eq(Format.SequenceLabel("SHUTTING_DOWN", "Standby"), "STANDBY")
		t.eq(Format.SequenceLabel("OPERATIONAL", ""), "")
		t.eq(Format.SequenceLabel("STARTING", "NewStage"), "NEWSTAGE")
		t.eq(Format.SequenceIndex("STARTING", "Electrical"), 3)
		t.eq(Format.SequenceIndex("SHUTTING_DOWN", "DisplaysOff"), 4)
		t.eq(Format.SequenceIndex("STARTING", "DisplaysOff"), 0)
	end)

	------------------------------------------------------------------------
	-- Status texts
	------------------------------------------------------------------------

	t.test("engine status", function()
		t.eq((Status.Engine(walker({ [Attributes.PowerState] = "STANDBY" }), NOW)), "OFFLINE")
		local text, tone = Status.Engine(walker({ [Attributes.PowerState] = "STANDBY", [Attributes.EngineRestartAt] = NOW + 4 }), NOW)
		t.eq(text, "LOCKOUT 4.0s")
		t.eq(tone, "Warning")
		t.eq((Status.Engine(walker({}), NOW)), "ONLINE")
		t.eq((Status.Engine(walker({ [Attributes.EngineTemp] = Config.Engine.WarningTemp + 1 }), NOW)), "HIGH TEMP")
		t.eq((Status.Engine(walker({ [Attributes.EngineTemp] = Config.Engine.OverheatTemp + 1 }), NOW)), "OVERHEATING")
		t.eq((Status.Engine(walker({ [Attributes.EngineTemp] = Config.Engine.CriticalTemp + 1 }), NOW)), "CRITICAL TEMP")
		t.eq((Status.Engine(walker({}, { Engine = 0 }), NOW)), "FAILED")
		t.eq((Status.Engine(walker({ [Attributes.PowerState] = "STARTING" }), NOW)), "STARTING")
	end)

	t.test("weapon status", function()
		t.eq((Status.Weapon(walker({}), NOW)), "READY")
		t.eq((Status.Weapon(walker({ [Attributes.OpMode] = "Recon" }), NOW)), "SAFE")
		t.eq((Status.Weapon(walker({ [Attributes.WeaponJammedUntil] = NOW + 1 }), NOW)), "JAMMED")
		t.eq((Status.Weapon(walker({ [Attributes.Overheated] = true, [Attributes.Heat] = 1 }), NOW)), "OVERHEATED")
		t.eq((Status.Weapon(walker({ [Attributes.PowerState] = "STANDBY" }), NOW)), "OFFLINE")
		local text, tone = Status.Weapon(walker({}, { Weapon = 0 }), NOW)
		t.eq(text, "OFFLINE")
		t.eq(tone, "Danger")
	end)

	t.test("shield status", function()
		t.eq((Status.Shield(walker({}), NOW)), "READY")
		t.eq((Status.Shield(walker({ [Attributes.ShieldActive] = true }), NOW)), "ACTIVE")
		t.eq((Status.Shield(walker({ [Attributes.ShieldEnergy] = 50 }), NOW)), "RECHARGING")
		t.eq((Status.Shield(walker({ [Attributes.ShieldEnergy] = 0, [Attributes.ShieldCooldownUntil] = NOW + 5 }), NOW)), "DEPLETED")
		t.eq((Status.Shield(walker({ [Attributes.ShieldCooldownUntil] = NOW + 0.5 }), NOW)), "COOLDOWN")
		t.eq((Status.Shield(walker({ [Attributes.ShieldFailed] = true }), NOW)), "FAILED")
		t.eq((Status.Shield(walker({}, { ShieldGenerator = 0 }), NOW)), "FAILED")
		t.eq((Status.Shield(walker({ [Attributes.OpMode] = "Recon" }), NOW)), "UNAVAILABLE")
	end)

	t.test("jump readiness", function()
		local text, ready = Status.Jump(walker({}), NOW)
		t.eq(text, "READY")
		t.truthy(ready)
		text, ready = Status.Jump(walker({ [Attributes.JumpReadyAt] = NOW + 1.5 }), NOW)
		t.eq(text, "COOLDOWN 1.5s")
		t.falsy(ready)
		t.eq((Status.Jump(walker({ [Attributes.MotionState] = "AIRBORNE" }), NOW)), "AIRBORNE")
		t.eq((Status.Jump(walker({ [Attributes.PowerState] = "STANDBY" }), NOW)), "ENGINE OFFLINE")
		t.eq((Status.Jump(walker({}, { LeftLeg = 10 }), NOW)), "LEG DAMAGE")
		t.eq((Status.Jump(walker({ [Attributes.OpMode] = "Maintenance" }), NOW)), "MOVEMENT LOCKED")
		t.near(Status.JumpCharge(walker({ [Attributes.JumpReadyAt] = NOW + Config.Jump.Cooldown / 2 }), NOW), 0.5, 1e-9)
		t.eq(Status.JumpCharge(walker({}), NOW), 1)
	end)

	t.test("scan status and helpers", function()
		t.eq((Status.Scan(walker({ [Attributes.OpMode] = "Recon" }), NOW)), "READY")
		t.eq((Status.Scan(walker({}), NOW)), "UNAVAILABLE")
		t.eq((Status.Scan(walker({ [Attributes.OpMode] = "Recon", [Attributes.ScanUntil] = NOW + 3 }), NOW)), "SCANNING 3.0s")
		t.eq(Status.ModeIndex("Fast"), 3)
		t.eq(Status.ModeIndex("nonsense"), 1)
		t.eq(Status.TempFraction(Config.Engine.AmbientTemp), 0)
		t.eq(Status.TempFraction(Config.Engine.CriticalTemp + 50), 1)
		t.eq(Status.TempTone(Config.Engine.OverheatTemp), "Danger")
		t.eq(Status.StateTone("EMERGENCY"), "Danger")
		t.eq(Status.StateTone("MOVING"), "Good")
		t.eq(Status.ModesAllowing("Scan"), "RECON / TRAINING")
	end)

	------------------------------------------------------------------------
	-- Button rules
	------------------------------------------------------------------------

	local function checkConsistency(rules)
		for _, name in Status.ButtonOrder do
			local r = rules[name]
			t.truthy(r, "rule for " .. name)
			if r.Enabled then
				t.eq(r.Reason, nil, name .. " enabled without reason")
			else
				t.truthy(type(r.Reason) == "string" and #r.Reason > 0, name .. " disabled needs a reason")
			end
		end
	end

	t.test("buttons in standby", function()
		local rules = Status.ButtonRules(walker({ [Attributes.PowerState] = "STANDBY" }), NOW, CTX)
		checkConsistency(rules)
		t.truthy(rules.Engine.Enabled)
		t.eq(rules.Engine.Label, "ENGINE START")
		t.falsy(rules.Engine.Active)
		t.truthy(rules.Exit.Enabled, "engine off: exit allowed")
		t.falsy(rules.Shield.Enabled)
		t.eq(rules.Shield.Reason, "ENGINE OFFLINE")
		t.falsy(rules.Jump.Enabled)
		t.falsy(rules.CycleMode.Enabled)
	end)

	t.test("buttons while operational in combat", function()
		local rules = Status.ButtonRules(walker({}), NOW, CTX)
		checkConsistency(rules)
		t.truthy(rules.Engine.Enabled)
		t.truthy(rules.Engine.Active)
		t.eq(rules.Engine.Label, "ENGINE STOP")
		t.falsy(rules.Exit.Enabled, "pilot lock while running")
		t.eq(rules.Exit.Reason, "SHUT DOWN THE ENGINE BEFORE EXITING")
		t.falsy(rules.Scan.Enabled, "no scan in combat")
		t.eq(rules.Scan.Reason, "SCAN REQUIRES RECON / TRAINING MODE")
		t.truthy(rules.Shield.Enabled)
		t.truthy(rules.Jump.Enabled)
		t.truthy(rules.CycleMode.Enabled)
		t.eq(rules.CycleMode.Label, "MODE STD")
		t.truthy(rules.Crouch.Enabled)
		t.truthy(rules.Camera.Enabled)
		t.eq(rules.Camera.Label, "CAM EXT")
	end)

	t.test("buttons follow op mode, shield and scan state", function()
		local recon = Status.ButtonRules(walker({ [Attributes.OpMode] = "Recon" }), NOW, CTX)
		t.truthy(recon.Scan.Enabled)
		t.falsy(recon.Shield.Enabled)
		t.eq(recon.Shield.Reason, "SHIELD UNAVAILABLE IN RECONNAISSANCE MODE")

		local scanning = Status.ButtonRules(walker({ [Attributes.OpMode] = "Recon", [Attributes.ScanUntil] = NOW + 2 }), NOW, CTX)
		t.falsy(scanning.Scan.Enabled)
		t.truthy(scanning.Scan.Active)

		local cooling = Status.ButtonRules(walker({ [Attributes.OpMode] = "Recon", [Attributes.ScanReadyAt] = NOW + 12 }), NOW, CTX)
		t.eq(cooling.Scan.Reason, "SCAN RECHARGING 12s")

		local failed = Status.ButtonRules(walker({}, { ShieldGenerator = 0 }), NOW, CTX)
		t.eq(failed.Shield.Reason, "SHIELD GENERATOR FAILURE")

		local active = Status.ButtonRules(walker({ [Attributes.ShieldActive] = true, [Attributes.OpMode] = "Recon" }), NOW, CTX)
		t.truthy(active.Shield.Enabled, "an active shield can always be lowered")
		t.truthy(active.Shield.Active)

		local low = Status.ButtonRules(walker({ [Attributes.ShieldEnergy] = Config.Shield.MinActivateEnergy - 1 }), NOW, CTX)
		t.eq(low.Shield.Reason, "INSUFFICIENT SHIELD ENERGY")

		local maintenance = Status.ButtonRules(walker({ [Attributes.OpMode] = "Maintenance" }), NOW, CTX)
		t.falsy(maintenance.CycleMode.Enabled)
		t.falsy(maintenance.Jump.Enabled)
		t.falsy(maintenance.Crouch.Enabled)
		local crouched = Status.ButtonRules(walker({ [Attributes.OpMode] = "Maintenance", [Attributes.Crouch] = true }), NOW, CTX)
		t.truthy(crouched.Crouch.Enabled, "can always stand back up")
		t.truthy(crouched.Crouch.Active)
	end)

	t.test("buttons while airborne, destroyed, locked out", function()
		local air = Status.ButtonRules(walker({ [Attributes.MotionState] = "AIRBORNE" }), NOW, CTX)
		checkConsistency(air)
		t.falsy(air.Engine.Enabled)
		t.eq(air.Crouch.Reason, "AIRBORNE")
		t.falsy(air.Jump.Enabled)
		t.truthy(air.Jump.Active)

		local dead = Status.ButtonRules(walker({ [Attributes.PowerState] = "DESTROYED" }), NOW, CTX)
		checkConsistency(dead)
		t.falsy(dead.Engine.Enabled)
		t.truthy(dead.Exit.Enabled, "forced release when destroyed")

		local lockout = Status.ButtonRules(walker({ [Attributes.PowerState] = "STANDBY", [Attributes.EngineRestartAt] = NOW + 6 }), NOW, CTX)
		t.eq(lockout.Engine.Reason, "RESTART LOCKOUT 6.0s")

		local broken = Status.ButtonRules(walker({ [Attributes.PowerState] = "STANDBY" }, { Engine = 0 }), NOW, CTX)
		t.eq(broken.Engine.Reason, "ENGINE FAILURE - REPAIR REQUIRED")

		local stopping = Status.ButtonRules(walker({ [Attributes.PowerState] = "SHUTTING_DOWN" }), NOW, CTX)
		t.eq(stopping.Exit.Reason, "WAIT FOR SHUTDOWN TO COMPLETE")
		t.falsy(stopping.Engine.Enabled)
	end)

	t.test("camera, menu and diagnostics mirror local state", function()
		local rules = Status.ButtonRules(walker({}), NOW, { CameraMode = "Cockpit", MenuOpen = true, DiagnosticsOpen = true })
		t.truthy(rules.Camera.Active)
		t.eq(rules.Camera.Label, "CAM CKPT")
		t.truthy(rules.Menu.Active)
		t.truthy(rules.Diagnostics.Active)
	end)

	------------------------------------------------------------------------
	-- Emergency list
	------------------------------------------------------------------------

	t.test("healthy walker has no alerts", function()
		local s = walker({})
		local alerts = Status.Alerts(s)
		t.eq(#alerts, 0)
		t.eq(Status.AlertLevel(s, alerts), "None")
	end)

	t.test("alerts come from the server flags, critical first", function()
		local s = walker({ [Attributes.EmergencyFlags] = "LEFT_LEG_DAMAGED,ENGINE_FAILURE, ENGINE_FAILURE,," })
		local alerts = Status.Alerts(s)
		t.eq(#alerts, 2)
		t.eq(alerts[1].Code, "ENGINE_FAILURE")
		t.eq(alerts[1].Text, "ENGINE FAILURE")
		t.eq(alerts[1].Severity, "Critical")
		t.eq(alerts[2].Code, "LEFT_LEG_DAMAGED")
		t.eq(alerts[2].Severity, "Warning")
		t.eq(Status.AlertLevel(s, alerts), "Critical")
	end)

	t.test("alerts match ComponentModel flags for real damage", function()
		local health = ComponentModel.Full()
		ComponentModel.ApplyDamage(health, "Weapon", 10000)
		ComponentModel.ApplyDamage(health, "RightLeg", Config.Components.MaxHealth.RightLeg * 0.8)
		local flags = ComponentModel.EmergencyFlags(health, false)
		local s = walker({ [Attributes.EmergencyFlags] = table.concat(flags, ",") }, health)
		local alerts = Status.Alerts(s)
		t.eq(#alerts, #flags)
		local texts = {}
		for _, a in alerts do
			texts[a.Text] = true
		end
		for _, code in flags do
			t.truthy(texts[ComponentModel.FlagText(code)], "missing " .. code)
		end
		t.truthy(texts["WEAPON SYSTEM OFFLINE"])
		t.falsy(texts["ENGINE FAILURE"], "engine is fine")
	end)

	t.test("thermal alerts only while the engine runs", function()
		local hot = walker({ [Attributes.EngineTemp] = Config.Engine.WarningTemp + 1 })
		local alerts = Status.Alerts(hot)
		t.eq(#alerts, 1)
		t.eq(alerts[1].Text, "ENGINE TEMPERATURE HIGH")
		t.eq(Status.AlertLevel(hot, alerts), "Warning")

		local cooling = walker({ [Attributes.PowerState] = "STANDBY", [Attributes.EngineTemp] = Config.Engine.WarningTemp + 1 })
		t.eq(#Status.Alerts(cooling), 0)

		local overheat = walker({ [Attributes.EngineTemp] = Config.Engine.OverheatTemp + 2, [Attributes.EmergencyFlags] = "OVERHEAT" })
		local list = Status.Alerts(overheat)
		t.eq(#list, 1, "flag and derived overheat are merged")
		t.eq(list[1].Text, "ENGINE OVERHEATING")

		local weapon = Status.Alerts(walker({ [Attributes.Overheated] = true }))
		t.eq(#weapon, 1)
		t.eq(weapon[1].Text, "WEAPON OVERHEATED")
	end)

	t.test("destroyed and emergency levels", function()
		local dead = walker({ [Attributes.PowerState] = "DESTROYED", [Attributes.EmergencyFlags] = "CRITICAL_DAMAGE" })
		local alerts = Status.Alerts(dead)
		t.eq(alerts[1].Text, "WALKER DESTROYED")
		t.eq(alerts[2].Text, "CRITICAL VEHICLE DAMAGE")
		t.eq(Status.AlertLevel(dead, alerts), "Emergency")
		local emergency = walker({ [Attributes.Emergency] = true, [Attributes.EmergencyFlags] = "ENGINE_CRITICAL" })
		t.eq(Status.AlertLevel(emergency, Status.Alerts(emergency)), "Emergency")
	end)

	------------------------------------------------------------------------
	-- Geometry
	------------------------------------------------------------------------

	t.test("compass headings", function()
		t.near(Geometry.HeadingFromLook(Vector3.new(0, 0, -1)), 0, 1e-9)
		t.near(Geometry.HeadingFromLook(Vector3.new(1, 0, 0)), 90, 1e-9)
		t.near(Geometry.HeadingFromLook(Vector3.new(0, 0, 1)), 180, 1e-9)
		t.near(Geometry.HeadingFromLook(Vector3.new(-1, 0.5, 0)), 270, 1e-9)
		t.near(Geometry.WrapDegrees(350), -10, 1e-9)
		t.near(Geometry.WrapDegrees(-190), 170, 1e-9)
		t.eq(Geometry.TravelHeading(Vector3.new(0.1, 0, 0), 0.5), nil)
		t.near(Geometry.TravelHeading(Vector3.new(0, 3, 5), 0.5), 180, 1e-9)
	end)

	t.test("radar mapping is heading-up", function()
		local p, inside = Geometry.RadarPoint(Vector3.new(0, 0, -150), 0, 300)
		t.near(p.X, 0, 1e-6)
		t.near(p.Y, -0.5, 1e-6)
		t.truthy(inside)
		p = Geometry.RadarPoint(Vector3.new(150, 40, 0), 0, 300)
		t.near(p.X, 0.5, 1e-6)
		t.near(p.Y, 0, 1e-6)
		-- Facing east: east is straight ahead (up), south is to the right.
		p = Geometry.RadarPoint(Vector3.new(100, 0, 0), 90, 300)
		t.near(p.X, 0, 1e-6)
		t.near(p.Y, -1 / 3, 1e-6)
		p = Geometry.RadarPoint(Vector3.new(0, 0, 100), 90, 300)
		t.near(p.X, 1 / 3, 1e-6)
		t.near(p.Y, 0, 1e-6)
		p, inside = Geometry.RadarPoint(Vector3.new(0, 0, -600), 0, 300)
		t.falsy(inside)
		t.near(p.Y, -1, 1e-6)
	end)

	t.test("relative angles and scope", function()
		local yaw, pitch, dist = Geometry.RelativeAngles(CFrame.new(), Vector3.new(10, 0, -10))
		t.near(yaw, 45, 1e-6)
		t.near(pitch, 0, 1e-6)
		t.near(dist, math.sqrt(200), 1e-6)
		yaw, pitch = Geometry.RelativeAngles(CFrame.new(), Vector3.new(0, 10, -10))
		t.near(yaw, 0, 1e-6)
		t.near(pitch, 45, 1e-6)
		-- Rotated +90 about Y the hull looks along -X.
		yaw = Geometry.RelativeAngles(CFrame.Angles(0, math.rad(90), 0), Vector3.new(-10, 0, 0))
		t.near(yaw, 0, 1e-4)

		local s, inside = Geometry.ScopePoint(0, 0, 45, 30)
		t.near(s.X, 0.5, 1e-6)
		t.near(s.Y, 0.5, 1e-6)
		t.truthy(inside)
		s = Geometry.ScopePoint(45, 30, 45, 30)
		t.near(s.X, 1, 1e-6)
		t.near(s.Y, 0, 1e-6)
		s, inside = Geometry.ScopePoint(90, 0, 45, 30)
		t.near(s.X, 1, 1e-6)
		t.falsy(inside)
	end)

	t.test("compass tape offsets", function()
		t.near(Geometry.TapeOffset(10, 0, 60), 1 / 6, 1e-9)
		t.near(Geometry.TapeOffset(350, 10, 60), -20 / 60, 1e-9)
		t.eq(Geometry.TapeOffset(180, 0, 60), nil)
	end)

	t.test("off-screen arrow placement", function()
		local vp = Vector2.new(800, 600)
		t.near(Geometry.EdgePoint(Vector2.new(1, 0), vp, 50).X, 750, 1e-4)
		local up = Geometry.EdgePoint(Vector2.new(0, -1), vp, 50)
		t.near(up.X, 400, 1e-4)
		t.near(up.Y, 50, 1e-4)
		local diag = Geometry.EdgePoint(Vector2.new(1, 1), vp, 50)
		t.near(diag.X, 650, 1e-4)
		t.near(diag.Y, 550, 1e-4)
		local zero = Geometry.EdgePoint(Vector2.zero, vp, 50)
		t.near(zero.Y, 550, 1e-4)
		t.near(Geometry.ArrowRotation(Vector2.new(0, -1)), 0, 1e-4)
		t.near(Geometry.ArrowRotation(Vector2.new(1, 0)), 90, 1e-4)
	end)

	t.test("screen radius, fit scale, faces, ring", function()
		t.near(Geometry.ScreenRadius(5, 100, 70, 768), 5 / (100 * math.tan(math.rad(35))) * 384, 1e-6)
		t.eq(Geometry.ScreenRadius(5, 0, 70, 768), 768)
		t.near(Geometry.FitScale(Vector2.new(1366, 768)), 1, 1e-9)
		t.near(Geometry.FitScale(Vector2.new(1920, 1080)), 1.25, 1e-9)
		t.near(Geometry.FitScale(Vector2.new(1280, 720)), math.min(1280 / 1366, 720 / 768), 1e-9)
		t.near(Geometry.FitScale(Vector2.new(800, 400)), 0.55, 1e-9)
		t.eq(Geometry.FitScale(Vector2.zero), 1)
		local size = Vector3.new(2, 3, 4)
		t.eq(Geometry.FaceSize(size, Enum.NormalId.Back), Vector2.new(2, 3))
		t.eq(Geometry.FaceSize(size, Enum.NormalId.Left), Vector2.new(4, 3))
		t.eq(Geometry.FaceSize(size, Enum.NormalId.Top), Vector2.new(2, 4))
		local p = Geometry.RingPoint(1, 4)
		t.near(p.X, math.sin(math.rad(45)), 1e-6)
		t.near(p.Y, -math.cos(math.rad(45)), 1e-6)
	end)
end
