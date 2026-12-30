-- RigBuilder / Cosmetics: structure of a built walker (proxy meshes) and
-- re-discovery from a model.
return function(t)
	local RigBuilder = t.require("ReplicatedStorage.Walker.Rig.RigBuilder")
	local Cosmetics = t.require("ReplicatedStorage.Walker.Rig.Cosmetics")
	local Manifest = t.require("ReplicatedStorage.Walker.Rig.RigManifest")
	local Customization = t.require("ReplicatedStorage.Walker.Sim.Customization")

	t.test("build creates every segment, motor, piece and cockpit part", function()
		local rig = RigBuilder.Build({ Name = "TestWalker" })
		local count = 0
		for _, name in Manifest.SegmentOrder do
			count += 1
			local seg = rig.Segments[name]
			t.truthy(seg, name)
			t.near(seg.CFrame.Position, Manifest.Segments[name].Pivot, 1e-4)
			local motor = rig.Motors[name]
			t.truthy(motor.Part1 == seg)
			local parentName = Manifest.Segments[name].Parent
			t.truthy(motor.Part0 == (if parentName then rig.Segments[parentName] else rig.Root))
			-- C0 reproduces the rest pose exactly
			t.near((motor.Part0.CFrame * motor.C0).Position, seg.CFrame.Position, 1e-4)
		end
		t.eq(count, 16)
		t.eq(#rig.Pieces, #Manifest.Pieces)
		t.truthy(rig.UsingProxy, "no meshes in the test place")
		for _, name in RigBuilder.DisplayNames do
			t.truthy(rig.Displays[name], name)
		end
		-- (Lune has no derived Attachment.WorldPosition; compose it)
		t.near(rig.Segments.Gun.CFrame * rig.Muzzle.Position, Manifest.Anchors.Muzzle, 1e-4)
		t.truthy(rig.Root.Anchored)
		t.truthy(rig.Root:FindFirstChild("Drive"))
		t.truthy(rig.Root:FindFirstChild("Upright"))
		t.eq(#rig.Headlights, 2)
		for _, piece in rig.Pieces do
			t.falsy(piece.CanCollide)
			t.truthy(piece.Massless)
			t.truthy(type(piece:GetAttribute("Component")) == "string")
		end
	end)

	t.test("preview build is anchored and has no physics constraints", function()
		local rig = RigBuilder.Build({ Preview = true })
		t.falsy(rig.Root:FindFirstChild("Drive"))
		for _, piece in rig.Pieces do
			t.truthy(piece.Anchored)
		end
		t.truthy(rig.Seat.Disabled)
	end)

	t.test("FromModel re-discovers the rig", function()
		local rig = RigBuilder.Build()
		local again = RigBuilder.FromModel(rig.Model)
		t.truthy(again)
		t.truthy(again.Root == rig.Root)
		t.truthy(again.Seat == rig.Seat)
		t.truthy(again.Muzzle == rig.Muzzle)
		t.eq(#again.Pieces, #rig.Pieces)
		t.eq(#again.Headlights, 2)
		rig.Model:FindFirstChild("Segments"):FindFirstChild("LeftFoot"):Destroy()
		t.eq(RigBuilder.FromModel(rig.Model), nil)
	end)

	t.test("cosmetics recolour by paint and are idempotent", function()
		local rig = RigBuilder.Build()
		local sel = Customization.FromPreset("Veteran")
		Cosmetics.Apply(rig, sel, { UnitNumber = "WR-123", Tally = 7 })
		local colors = Customization.Colors(sel)
		for _, piece in rig.Pieces do
			local paint = piece:GetAttribute("Paint")
			if paint == "Primary" then
				t.truthy(piece.Color == colors.Primary)
			end
		end
		local cosmetics = rig.Model:FindFirstChild("Cosmetics")
		local first = #cosmetics:GetDescendants()
		t.truthy(first > 0)
		Cosmetics.Apply(rig, sel, { UnitNumber = "WR-123", Tally = 7 })
		t.eq(#cosmetics:GetDescendants(), first)
		t.truthy(rig.Headlights[1].Color == colors.Light)
	end)
end
