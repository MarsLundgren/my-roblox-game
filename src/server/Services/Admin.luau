--!strict
-- Administrators and vehicle designations (SPEC section 10).
--
-- Who is an administrator:
--   * any UserId listed in Config.Admin.UserIds;
--   * members of Config.Admin.GroupId with rank >= Config.Admin.MinRank;
--   * the experience owner: the creator user, or the owner (rank 255) of the
--     creator group;
--   * everybody while running in Roblox Studio (RunService:IsStudio()), so
--     designation editing can be tested locally. Live servers never take this path.
-- Group ranks are looked up once per player (GroupService:GetGroupsAsync in
-- pcall, cached) when they join;
-- IsAdmin never yields.
--
-- Designations: admins may rename a deployed walker or change the default
-- designation/classification for new deployments. Text is validated with
-- Guard.DesignationText (upper case, letters/digits/space/-/./, length limits)
-- and passed through TextService filtering; text the filter alters is refused,
-- never shown. The default is persisted under a global DataStore key; when
-- DataStores are unavailable it lasts for this server only.

local GroupService = game:GetService("GroupService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage.Walker
local Attributes = require(Shared.Attributes)
local Config = require(Shared.Config)
local Guard = require(Shared.Net.Guard)
local Maid = require(Shared.Util.Maid)

local Admin = {}

local DEFAULT_KEY = "default_designation" -- Persistence global key
local EDIT_COOLDOWN = 2 -- seconds between designation edits per admin (filter API budget)
local RANK_RETRY_DELAY = 8
local BOARD_PROMPT_NAME = "BoardPrompt"

local services: { [string]: any } = {}
local groupAdmin: { [Player]: boolean } = {}
local lastEditAt: { [Player]: number } = {}
local override: { Designation: string, Classification: string }? = nil
local maid = Maid.new()

------------------------------------------------------------------------------
-- Admin checks
------------------------------------------------------------------------------

function Admin.IsAdmin(player: Player): boolean
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		return false
	end
	if RunService:IsStudio() then
		return true
	end
	if table.find(Config.Admin.UserIds, player.UserId) then
		return true
	end
	if game.CreatorType == Enum.CreatorType.User and player.UserId == game.CreatorId then
		return true
	end
	return groupAdmin[player] == true
end

-- Ranks of the player in every group they belong to (yields: web call).
-- Returns nil when the lookup failed.
local function groupRanks(player: Player): { [number]: number }?
	local ok, groups = pcall(function()
		return GroupService:GetGroupsAsync(player.UserId)
	end)
	if not ok or type(groups) ~= "table" then
		return nil
	end
	local ranks: { [number]: number } = {}
	for _, info in groups do
		if type(info) == "table" and type(info.Id) == "number" and type(info.Rank) == "number" then
			ranks[info.Id] = info.Rank
		end
	end
	return ranks
end

-- Group-based admin status. Returns nil when the lookup failed.
local function lookupGroupAdmin(player: Player): boolean?
	local ranks = groupRanks(player)
	if not ranks then
		return nil
	end
	local groupId = Config.Admin.GroupId
	if groupId and groupId > 0 and (ranks[groupId] or 0) >= Config.Admin.MinRank then
		return true
	end
	-- The owner of the creator group owns the experience.
	if game.CreatorType == Enum.CreatorType.Group and (ranks[game.CreatorId] or 0) >= 255 then
		return true
	end
	return false
end

local function refreshGroupAdmin(player: Player)
	local needsLookup = (Config.Admin.GroupId or 0) > 0 or game.CreatorType == Enum.CreatorType.Group
	if not needsLookup then
		return
	end
	for attempt = 1, 2 do
		local result = lookupGroupAdmin(player)
		if player.Parent ~= Players then
			return
		end
		if result ~= nil then
			local was = groupAdmin[player] == true
			groupAdmin[player] = result
			if result ~= was then
				-- Refresh the pilot's profile so the interface shows admin tools.
				local stats = services.Stats
				if stats then
					stats.SendProfile(player)
				end
			end
			return
		end
		if attempt == 1 then
			task.wait(RANK_RETRY_DELAY)
		end
	end
	warn("[Walker] Admin: group rank lookup failed for " .. player.Name .. "; treated as non-admin")
end

------------------------------------------------------------------------------
-- Designations
------------------------------------------------------------------------------

-- Designation and classification given to new deployments.
function Admin.DefaultDesignation(): (string, string)
	local current = override
	if current then
		return current.Designation, current.Classification
	end
	return Config.Identity.DefaultDesignation, Config.Identity.DefaultClassification
end

-- Filters text for broadcast to every player. Returns the text when the filter
-- leaves it unchanged, otherwise nil + reason.
local function filterText(text: string, player: Player): (string?, string?)
	local ok, result = pcall(function()
		local filtered = TextService:FilterStringAsync(text, player.UserId, Enum.TextFilterContext.PublicChat)
		return filtered:GetNonChatStringForBroadcastAsync()
	end)
	if not ok then
		warn("[Walker] Admin: text filtering failed: " .. tostring(result))
		return nil, "TEXT FILTER UNAVAILABLE, TRY AGAIN"
	end
	if result ~= text then
		return nil, "TEXT REJECTED BY FILTER"
	end
	return text, nil
end

-- Writes designation data onto a deployed walker (record, attributes and the
-- board prompt label).
local function applyToRecord(record: any, designation: string, classification: string)
	record.Designation = designation
	record.Classification = classification
	local model: Model? = record.Model
	if model and model.Parent then
		model:SetAttribute(Attributes.Designation, designation)
		model:SetAttribute(Attributes.Classification, classification)
		local prompt = model:FindFirstChild(BOARD_PROMPT_NAME, true)
		if prompt and prompt:IsA("ProximityPrompt") then
			prompt.ObjectText = designation
		end
	end
end

local function loadDefault()
	local persistence = services.Persistence
	if not persistence or not persistence.Available() then
		return
	end
	local ok, value = persistence.LoadGlobal(DEFAULT_KEY)
	if not ok or type(value) ~= "table" then
		return
	end
	-- Stored data is re-validated like any other input.
	local designation = Guard.DesignationText(value.Designation, Config.Identity.MaxDesignationLength)
	local classification = Guard.DesignationText(value.Classification, Config.Identity.MaxClassificationLength)
	if designation and classification and override == nil then
		override = { Designation = designation, Classification = classification }
	end
end

-- Request "SetDesignation" { WalkerId?, Designation, Classification }.
-- Returns (ok, error?, data?). Yields (text filtering, DataStore).
function Admin.SetDesignation(player: Player, args: { [string]: any }): (boolean, string?, any?)
	if not Admin.IsAdmin(player) then
		return false, "ADMINISTRATOR ACCESS REQUIRED", nil
	end
	local designation = Guard.DesignationText(args.Designation, Config.Identity.MaxDesignationLength)
	if not designation then
		return false, "INVALID DESIGNATION", nil
	end
	local classification = Guard.DesignationText(args.Classification, Config.Identity.MaxClassificationLength)
	if not classification then
		return false, "INVALID CLASSIFICATION", nil
	end
	local walkerId: string? = nil
	if args.WalkerId ~= nil then
		walkerId = Guard.String(args.WalkerId, 64)
		if not walkerId then
			return false, "INVALID WALKER", nil
		end
	end

	local now = os.clock()
	local last = lastEditAt[player]
	if last and now - last < EDIT_COOLDOWN then
		return false, "DESIGNATION EDIT COOLDOWN", nil
	end
	lastEditAt[player] = now

	local cleanDesignation, reasonD = filterText(designation, player)
	if not cleanDesignation then
		return false, reasonD, nil
	end
	local cleanClassification, reasonC = filterText(classification, player)
	if not cleanClassification then
		return false, reasonC, nil
	end

	if walkerId then
		local registry = services.WalkerRegistry
		local record = if registry then registry.Get(walkerId) else nil
		if not record then
			return false, "WALKER NOT FOUND", nil
		end
		applyToRecord(record, cleanDesignation, cleanClassification)
		print(string.format("[Walker] Admin %s set walker %s designation to %s / %s", player.Name, walkerId, cleanDesignation, cleanClassification))
		return true, nil, { WalkerId = walkerId, Designation = cleanDesignation, Classification = cleanClassification }
	end

	override = { Designation = cleanDesignation, Classification = cleanClassification }
	local saved = false
	local persistence = services.Persistence
	if persistence and persistence.Available() then
		saved = persistence.SaveGlobal(DEFAULT_KEY, { Designation = cleanDesignation, Classification = cleanClassification })
	end
	print(string.format("[Walker] Admin %s set the default designation to %s / %s%s", player.Name, cleanDesignation, cleanClassification, if saved then "" else " (this server only)"))
	return true, nil, { Designation = cleanDesignation, Classification = cleanClassification, Saved = saved }
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

function Admin.Init(registry: { [string]: any })
	services = registry
end

function Admin.Start()
	if RunService:IsStudio() then
		print("[Walker] Admin: running in Studio, every player is treated as an administrator.")
	end
	maid:Add(Players.PlayerAdded:Connect(function(player)
		refreshGroupAdmin(player)
	end))
	for _, player in Players:GetPlayers() do
		task.spawn(refreshGroupAdmin, player)
	end
	maid:Add(Players.PlayerRemoving:Connect(function(player)
		groupAdmin[player] = nil
		lastEditAt[player] = nil
	end))
	task.spawn(loadDefault)
end

return Admin
