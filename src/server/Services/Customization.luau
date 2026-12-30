--!strict
-- Walker customization (SPEC section 12): server-side validation, saving and
-- replication of a pilot's appearance selection.
--
-- Selections are palette indices and names from fixed lists (Sim/Customization),
-- validated exactly on the server. A pilot can only change their own profile
-- and their own deployed walker. The walker is recoloured on the server by
-- Rig/Cosmetics, so the result replicates to every player like any other part
-- change; the Customization attribute carries the JSON of the selection for
-- interfaces that display it.

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Attributes = require(Shared.Attributes)
local Config = require(Shared.Config)
local CustomizationSchema = require(Shared.Sim.Customization)
local Cosmetics = require(Shared.Rig.Cosmetics)
local Maid = require(Shared.Util.Maid)
local ProfileSchema = require(script.Parent.Data.ProfileSchema)

type Selection = CustomizationSchema.Selection

local Customization = {}

-- One service-tally mark per destroyed enemy walker plus one per
-- TARGETS_PER_TALLY destroyed targets (real statistics of the owner).
local TARGETS_PER_TALLY = 5

local services: { [string]: any } = {}
local lastApplyAt: { [Player]: number } = {}
local appliedTally: { [any]: number } = setmetatable({}, { __mode = "k" }) :: any
local maid = Maid.new()

local function ownerOf(record: any): Player?
	local owner: any = record.Owner
	if typeof(owner) == "Instance" and (owner :: Instance):IsA("Player") and (owner :: Player).Parent == Players then
		return owner :: Player
	end
	if type(record.OwnerUserId) == "number" then
		return Players:GetPlayerByUserId(record.OwnerUserId)
	end
	return nil
end

-- The owner's service tally from their lifetime statistics.
local function tallyFor(record: any): number
	local owner = ownerOf(record)
	local persistence = services.Persistence
	if not owner or not persistence then
		return 0
	end
	local profile = persistence.GetProfile(owner)
	if not profile then
		return 0
	end
	local stats = profile.Stats
	return math.floor((stats.WalkersDestroyed or 0) + (stats.TargetsDestroyed or 0) / TARGETS_PER_TALLY)
end

-- The pilot's saved selection (decoded from the profile), or the default.
function Customization.Get(player: Player): Selection
	local persistence = services.Persistence
	local profile = if persistence then persistence.GetProfile(player) else nil
	if profile then
		local selection = CustomizationSchema.Decode(profile.Customization)
		if selection then
			return selection
		end
	end
	return CustomizationSchema.Default()
end

-- Applies record.Customization (validated; falls back to the owner's saved
-- selection) to the walker's rig and attributes. Used by WalkerFactory after
-- building a walker and by this service after changes. Idempotent.
function Customization.ApplyToRecord(record: any)
	if type(record) ~= "table" or typeof(record.Model) ~= "Instance" then
		return
	end
	local selection = CustomizationSchema.Validate(record.Customization)
	if not selection then
		local owner = ownerOf(record)
		selection = if owner then Customization.Get(owner) else CustomizationSchema.Default()
	end
	local clean = selection :: Selection
	record.Customization = clean
	local tally = tallyFor(record)
	if record.Rig then
		local info = {
			UnitNumber = ProfileSchema.UnitNumber(if type(record.Serial) == "string" then record.Serial else ""),
			Tally = tally,
		}
		local ok, err = pcall(Cosmetics.Apply, record.Rig, clean, info)
		if not ok then
			warn("[Walker] Customization: cosmetics failed for walker " .. tostring(record.Id) .. ": " .. tostring(err))
		end
	end
	appliedTally[record] = tally
	local model = record.Model :: Model
	model:SetAttribute(Attributes.Customization, HttpService:JSONEncode(clean))
end

-- Re-applies the owner's walker when their service tally changed and the
-- ServiceTally marking is shown (called by Stats after kills).
function Customization.RefreshTally(player: Player)
	local registry = services.WalkerRegistry
	local record = if registry then registry.ByOwner(player.UserId) else nil
	if not record or record.Power == "DESTROYED" then
		return
	end
	local selection = record.Customization
	if type(selection) ~= "table" or selection.Marking ~= "ServiceTally" then
		return
	end
	if appliedTally[record] ~= tallyFor(record) then
		Customization.ApplyToRecord(record)
	end
end

-- Request "ApplyCustomization" { Selection }. Validates, saves to the profile
-- and applies to the pilot's deployed walker (unless it is destroyed).
-- Returns (ok, error?, data?).
function Customization.HandleApply(player: Player, raw: any): (boolean, string?, any?)
	local selection, reason = CustomizationSchema.Validate(raw)
	if not selection then
		return false, "INVALID SELECTION: " .. string.upper(reason or "unknown"), nil
	end
	local now = os.clock()
	local last = lastApplyAt[player]
	if last and now - last < Config.Customization.ApplyCooldown then
		return false, "CUSTOMIZATION COOLDOWN", nil
	end
	local persistence = services.Persistence
	if not persistence or not persistence.GetProfile(player) then
		return false, "PROFILE LOADING", nil
	end
	lastApplyAt[player] = now
	local clean = selection :: Selection
	persistence.Update(player, function(profile: ProfileSchema.Profile)
		profile.Customization = CustomizationSchema.Encode(clean)
	end)

	local appliedToWalker = false
	local registry = services.WalkerRegistry
	local record = if registry then registry.ByOwner(player.UserId) else nil
	if record and record.Power ~= "DESTROYED" then
		record.Customization = clean
		Customization.ApplyToRecord(record)
		appliedToWalker = true
	end

	local stats = services.Stats
	if stats then
		stats.SendProfile(player)
	end
	return true, nil, { Selection = clean, AppliedToWalker = appliedToWalker }
end

function Customization.Init(registry: { [string]: any })
	services = registry
end

function Customization.Start()
	maid:Add(Players.PlayerRemoving:Connect(function(player)
		lastApplyAt[player] = nil
	end))
	local registry = services.WalkerRegistry
	if registry and registry.Removed then
		maid:Add(registry.Removed:Connect(function(record: any)
			appliedTally[record] = nil
		end))
	end
end

return Customization
