--!strict
-- Tracks walker models on the client: which walkers exist, which one the
-- local player pilots / owns, and fires signals when that changes. Every
-- client controller gets its "current walker" from here.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Attributes = require(Shared:WaitForChild("Attributes"))
local Config = require(Shared:WaitForChild("Config"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))

local WalkerWatcher = {}

local localPlayer = Players.LocalPlayer

-- (model: Model)
WalkerWatcher.WalkerAdded = Signal.new()
-- (model: Model)
WalkerWatcher.WalkerRemoving = Signal.new()
-- (newModel: Model?, oldModel: Model?) when the local player starts/stops piloting
WalkerWatcher.PilotChanged = Signal.new()
-- (newModel: Model?, oldModel: Model?) when the local player's deployed walker changes
WalkerWatcher.OwnedChanged = Signal.new()

local walkers: { [Model]: boolean } = {}
local piloted: Model? = nil
local owned: Model? = nil
local started = false

local function recompute()
	local newPiloted: Model? = nil
	local newOwned: Model? = nil
	for model in walkers do
		if model.Parent == nil then
			continue
		end
		if model:GetAttribute(Attributes.PilotUserId) == localPlayer.UserId then
			newPiloted = model
		end
		if model:GetAttribute(Attributes.OwnerUserId) == localPlayer.UserId then
			newOwned = model
		end
	end
	if newPiloted ~= piloted then
		local old = piloted
		piloted = newPiloted
		WalkerWatcher.PilotChanged:Fire(newPiloted, old)
	end
	if newOwned ~= owned then
		local old = owned
		owned = newOwned
		WalkerWatcher.OwnedChanged:Fire(newOwned, old)
	end
end

local function track(model: Instance)
	if not model:IsA("Model") or walkers[model] then
		return
	end
	-- Attributes are replicated with the instance, but wait briefly in case
	-- the model arrived before its identity attribute was set.
	if not WalkerQuery.IsWalker(model) then
		local deadline = os.clock() + 5
		while model.Parent and not WalkerQuery.IsWalker(model) and os.clock() < deadline do
			model:GetAttributeChangedSignal(Attributes.WalkerId):Wait()
		end
		if not WalkerQuery.IsWalker(model) then
			return
		end
	end
	walkers[model] = true
	model:GetAttributeChangedSignal(Attributes.PilotUserId):Connect(recompute)
	model:GetAttributeChangedSignal(Attributes.OwnerUserId):Connect(recompute)
	WalkerWatcher.WalkerAdded:Fire(model)
	recompute()
end

local function untrack(model: Instance)
	if not model:IsA("Model") or not walkers[model] then
		return
	end
	WalkerWatcher.WalkerRemoving:Fire(model)
	walkers[model] = nil
	recompute()
end

function WalkerWatcher.Start()
	if started then
		return
	end
	started = true
	local folder = Workspace:WaitForChild(Config.Deployment.WalkerFolderName)
	folder.ChildAdded:Connect(function(child)
		task.spawn(track, child)
	end)
	folder.ChildRemoved:Connect(untrack)
	for _, child in folder:GetChildren() do
		task.spawn(track, child)
	end
end

-- The walker the local player is piloting, if any.
function WalkerWatcher.Piloted(): Model?
	if piloted and piloted.Parent == nil then
		return nil
	end
	return piloted
end

-- The walker deployed by the local player, if any.
function WalkerWatcher.Owned(): Model?
	if owned and owned.Parent == nil then
		return nil
	end
	return owned
end

-- The walker the interface should describe: piloted, else owned.
function WalkerWatcher.Focus(): Model?
	return WalkerWatcher.Piloted() or WalkerWatcher.Owned()
end

function WalkerWatcher.All(): { Model }
	local out = {}
	for model in walkers do
		if model.Parent then
			table.insert(out, model)
		end
	end
	return out
end

function WalkerWatcher.Id(model: Model?): string?
	if not model then
		return nil
	end
	local id = model:GetAttribute(Attributes.WalkerId)
	return if type(id) == "string" then id else nil
end

return WalkerWatcher
