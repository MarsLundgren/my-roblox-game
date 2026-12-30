-- Core contract tests: state machine, damage model, IK sanity.
return function(t)
	local VehicleState = t.require("ReplicatedStorage.Walker.State.VehicleState")
	local ComponentModel = t.require("ReplicatedStorage.Walker.Sim.ComponentModel")
	local LegIK = t.require("ReplicatedStorage.Walker.Sim.LegIK")
	local Config = t.require("ReplicatedStorage.Walker.Config")

	t.test("power transitions follow the table", function()
		t.truthy(VehicleState.CanTransitionPower("STORED", "DEPLOYING"))
		t.truthy(VehicleState.CanTransitionPower("STANDBY", "STARTING"))
		t.falsy(VehicleState.CanTransitionPower("STORED", "OPERATIONAL"), "cannot skip startup")
		t.falsy(VehicleState.CanTransitionPower("OPERATIONAL", "STORED"), "cannot store while running")
		t.falsy(VehicleState.CanTransitionPower("DESTROYED", "OPERATIONAL"))
		t.truthy(VehicleState.CanTransitionPower("OPERATIONAL", "DESTROYED"))
	end)

	t.test("motion transitions reject airborne jumps", function()
		t.falsy(VehicleState.CanTransitionMotion("AIRBORNE", "JUMP_PREP"))
		t.truthy(VehicleState.CanTransitionMotion("IDLE", "JUMP_PREP"))
		t.falsy(VehicleState.CanTransitionMotion("IDLE", "IDLE"))
	end)

	t.test("display state priority", function()
		local none = { Overheating = false, Damaged = false, Emergency = false }
		t.eq(VehicleState.Display("OPERATIONAL", "IDLE", none), "OPERATIONAL")
		t.eq(VehicleState.Display("OPERATIONAL", "MOVING", none), "MOVING")
		t.eq(VehicleState.Display("OPERATIONAL", "JUMP_PREP", none), "JUMPING")
		t.eq(VehicleState.Display("OPERATIONAL", "MOVING", { Overheating = true, Damaged = false, Emergency = false }), "OVERHEATING")
		t.eq(VehicleState.Display("OPERATIONAL", "IDLE", { Overheating = true, Damaged = true, Emergency = true }), "EMERGENCY")
		t.eq(VehicleState.Display("STANDBY", "IDLE", { Overheating = true, Damaged = true, Emergency = true }), "STANDBY")
	end)

	t.test("full health has no emergency flags", function()
		local h = ComponentModel.Full()
		t.eq(#ComponentModel.EmergencyFlags(h, false), 0)
		local e = ComponentModel.Effects(h)
		t.falsy(e.Emergency)
		t.falsy(e.Destroyed)
		t.near(e.SpeedMultiplier, 1, 1e-9)
		t.near(e.Integrity, 1, 1e-9)
	end)

	t.test("left leg damage only reports the left leg", function()
		local h = ComponentModel.Full()
		ComponentModel.ApplyDamage(h, "LeftLeg", Config.Components.MaxHealth.LeftLeg * 0.9)
		local flags = ComponentModel.EmergencyFlags(h, false)
		t.eq(#flags, 1)
		t.eq(flags[1], "LEFT_LEG_DAMAGED")
		local e = ComponentModel.Effects(h)
		t.truthy(e.StepAsymmetry < 0, "left weaker -> negative asymmetry")
		t.truthy(e.SpeedMultiplier < 1)
		t.truthy(e.WeaponOnline)
	end)

	t.test("weapon destroyed reports WEAPON_OFFLINE", function()
		local h = ComponentModel.Full()
		ComponentModel.ApplyDamage(h, "Weapon", 10000)
		t.eq(h.Weapon, 0)
		t.falsy(ComponentModel.Effects(h).WeaponOnline)
		t.truthy(table.find(ComponentModel.EmergencyFlags(h, false), "WEAPON_OFFLINE") ~= nil)
	end)

	t.test("signed angle about X matches CFrame.Angles", function()
		local from = Vector3.new(0, -1, 0.3).Unit
		for _, theta in { -1.2, -0.3, 0, 0.4, 1.1 } do
			local to = (CFrame.Angles(theta, 0, 0) * from)
			t.near(LegIK.SignedAngleAboutX(from, to), theta, 1e-6, "theta " .. theta)
			t.near(LegIK.RotX(from, theta), to, 1e-6)
		end
	end)

	t.test("IK at the rest ankle reproduces the rest pose", function()
		for _, side in { "Left", "Right" } do
			local rig = LegIK.BuildRig(side)
			local sol = LegIK.Solve(rig, rig.Ankle)
			t.near(sol.Knee, rig.Knee, 0.05, side .. " knee")
			t.near(sol.Hock, rig.Hock, 0.05, side .. " hock")
			t.near(sol.Ankle, rig.Ankle, 0.05, side .. " ankle")
			t.near(sol.ThighAngle, 0, 0.02)
			t.near(sol.CalfAngle, 0, 0.02)
			t.truthy(sol.Reached)
		end
	end)

	t.test("IK reaches a raised and forward foot without inverting the knee", function()
		local rig = LegIK.BuildRig("Left")
		local target = rig.Ankle + Vector3.new(0, 1.2, -1.5)
		local sol = LegIK.Solve(rig, target)
		t.near(sol.Ankle, target, 0.35, "ankle reaches target")
		t.near((sol.Knee - sol.Hip).Magnitude, rig.Thigh, 1e-3, "thigh length kept")
		t.near((sol.Hock - sol.Knee).Magnitude, rig.Calf, 1e-3, "calf length kept")
		-- knee stays on the same side of the hip-hock line as at rest (behind/up)
		local function side(k, h, hk)
			local a, b = hk - h, k - h
			return a.Y * b.Z - a.Z * b.Y
		end
		t.truthy(side(sol.Knee, sol.Hip, sol.Hock) * side(rig.Knee, rig.Hip, rig.Hock) > 0, "knee bend direction preserved")
	end)
end
