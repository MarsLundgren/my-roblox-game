--!strict
-- Builds walker models and their server records (RigBuilder + Cosmetics +
-- initial state) and tears them down again. New walkers start STORED; the
-- Deployment service moves them to DEPLOYING.

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local ComponentModel = require(Shared.Sim.ComponentModel)
local ShieldModel = require(Shared.Sim.ShieldModel)
local HeatModel = require(Shared.Sim.HeatModel)
local EngineModel = require(Shared.Sim.EngineModel)
local CustomizationSchema = require(Shared.Sim.Customization)
local RigBuilder = require(Shared.Rig.RigBuilder)
local Maid = require(Shared.Util.Maid)

local Server = script.Parent.Parent
local Types = require(Server.Types)
local ProfileSchema = require(script.Parent.Data.ProfileSchema)

type WalkerRecord = Types.WalkerRecord

local WalkerFactory = {}

local services: { [string]: any } = {}

function WalkerFactory.Folder(): Folder
	local existing = Workspace:FindFirstChild(Config.Deployment.WalkerFolderName)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = Config.Deployment.WalkerFolderName
	folder.Parent = Workspace
	return folder
end

local function newId(): string
	return string.sub(string.gsub(HttpService:GenerateGUID(false), "-", ""), 1, 12)
end

-- Builds and registers a walker for `owner` with its model origin (ground
-- under the hips) at `cframe`.
function WalkerFactory.Create(owner: Player, cframe: CFrame): WalkerRecord
	local id = newId()
	local rig = RigBuilder.Build({ Name = "Walker_" .. id })
	local model = rig.Model
	model:PivotTo(cframe)

	local admin = services.Admin
	local designation, classification = Config.Identity.DefaultDesignation, Config.Identity.DefaultClassification
	if admin then
		designation, classification = admin.DefaultDesignation()
	end
	local customization = services.Customization
	local selection = if customization then customization.Get(owner) else CustomizationSchema.Default()

	local t = Workspace:GetServerTimeNow()
	local engine = EngineModel.new()
	local record: WalkerRecord = {
		Id = id,
		Serial = ProfileSchema.SerialFor(owner.UserId),
		Model = model,
		Root = rig.Root,
		Rig = rig,
		Seat = rig.Seat,
		OwnerUserId = owner.UserId,
		Owner = owner,
		Pilot = nil,

		Designation = designation,
		Classification = classification,
		Customization = selection,

		Power = "STORED",
		Motion = "IDLE",
		PowerChangedAt = t,
		MotionChangedAt = t,
		SequenceStage = "",

		MoveMode = Config.Movement.DefaultMode,
		Crouch = false,
		OpMode = Config.OpModes.Default,
		OpModeChangedAt = t,

		Health = ComponentModel.Full(),
		Effects = ComponentModel.Effects(ComponentModel.Full()),
		Shield = ShieldModel.new(),
		Heat = HeatModel.new(),
		Engine = engine,

		AimYaw = 0,
		AimPitch = 0,
		LastFireAt = 0,
		ShotsFired = 0,
		WeaponJammedUntil = 0,
		EngineRestartAt = 0,
		JumpReadyAt = 0,
		ScanUntil = 0,
		ScanReadyAt = 0,
		Repairing = "",

		LastGuardPosition = rig.Root.Position,
		LastGuardTime = t,
		Violations = 0,

		DestroyedAt = nil,
		Maid = Maid.new(),
	}

	model.Parent = WalkerFactory.Folder()
	if customization then
		customization.ApplyToRecord(record)
	end
	services.WalkerRegistry.Add(record)
	return record
end

function WalkerFactory.Remove(record: WalkerRecord)
	local vehicle = services.VehicleController
	if vehicle and record.Pilot then
		vehicle.Unboard(record, nil)
	end
	services.WalkerRegistry.Remove(record)
	record.Maid:Destroy()
	record.Model:Destroy()
end

function WalkerFactory.Init(registry: { [string]: any })
	services = registry
end

-- Loads the uploaded walker model (Config.Rig.MeshAssetId) into
-- ReplicatedStorage.WalkerAssets when it was not imported in Studio.
local function loadMeshAsset()
	if RigBuilder.MeshSource() or Config.Rig.MeshAssetId <= 0 then
		return
	end
	local ok, result = pcall(function()
		return game:GetService("InsertService"):LoadAsset(Config.Rig.MeshAssetId)
	end)
	if not ok or not result then
		warn("[Walker] Could not load walker model asset " .. Config.Rig.MeshAssetId .. ": " .. tostring(result))
		return
	end
	local model = result:FindFirstChildWhichIsA("Model") or result
	model.Name = Config.Rig.MeshModelName
	local assets = ReplicatedStorage:FindFirstChild("WalkerAssets")
	if not assets then
		assets = Instance.new("Folder")
		assets.Name = "WalkerAssets"
		assets.Parent = ReplicatedStorage
	end
	model.Parent = assets
	print("[Walker] Loaded walker model asset " .. Config.Rig.MeshAssetId)
end

function WalkerFactory.Start()
	loadMeshAsset()
	WalkerFactory.Folder()
end

return WalkerFactory
