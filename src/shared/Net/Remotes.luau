--!strict
-- Remote contract. The server creates every remote under ReplicatedStorage.WalkerRemotes
-- (Remotes.InitServer); clients fetch them with Remotes.Get*. Payload shapes are
-- documented next to each name and validated on the server by Net/Guard.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Remotes = {}

Remotes.FolderName = "WalkerRemotes"

-- Client -> server, reliable. Payload: (walkerId: string, command: string, args: {[string]: any}?)
--   Commands (pilot of walkerId only):
--     "Engine"        { On: boolean }
--     "MoveMode"      { Mode: "Walk"|"Standard"|"Fast" }
--     "Crouch"        { On: boolean }
--     "Jump"          {}
--     "Fire"          { AimPoint: Vector3, LockTargetId: string? }
--     "Shield"        { On: boolean }
--     "Scan"          {}
--     "Exit"          {}
--     "OpMode"        { Mode: OpMode }
--     "Repair"        { Component: ComponentName }    (maintenance mode, at a bay)
--     "LockAchieved"  { TargetId: string }             (training lesson evidence; server re-checks)
Remotes.Command = "WalkerCommand"

-- Client -> server, unreliable. Payload: (walkerId: string, yaw: number, pitch: number)
-- Gun aim relative to the hull, radians, clamped by the server.
Remotes.Aim = "WalkerAim"

-- Server -> clients, reliable. Payload: (kind: string, data: {[string]: any})
--   "Bolt"        { WalkerId, Origin: Vector3, Direction: Vector3, Speed, Range, ShotId, ShooterUserId }
--   "Impact"      { ShotId, Position: Vector3, Normal: Vector3, Kind: "Shield"|"Armor"|"Target"|"World", WalkerId?, Component? }
--   "ShieldHit"   { WalkerId, Position: Vector3, Strength: number }
--   "ComponentFailure" { WalkerId, Component }
--   "Destroyed"   { WalkerId, Cause: string, Failed: {string} }
--   "Jammed"      { WalkerId, Until: number }
--   "TargetDestroyed" { TargetId, Position: Vector3 }
--   "Malfunction" { WalkerId, System: string }
Remotes.Fx = "WalkerFx"

-- Server -> one client, reliable. Payload: (kind: string, data: {[string]: any})
--   "Notice"   { Text: string, Level: "Info"|"Warning"|"Critical"|"Success" }
--   "XP"       { Amount: number, Reason: string, Level: number, XP: number, Next: number }
--   "LevelUp"  { Level: number }
--   "Profile"  { Stats, Session, Level, XP, Next, Lessons, Recent, History, Customization, Settings, Persistence: "Online"|"Offline" }
--   "Lesson"   { Id: string, Progress: number, Goal: number, Complete: boolean }
Remotes.Notify = "WalkerNotify"

-- Client -> server request/response (RemoteFunction). Payload: (request: string, args: {[string]: any}?)
-- Returns { Ok: boolean, Error: string?, Data: any? }
--   "Deploy"          { PadId: string? }
--   "Store"           {}
--   "GetProfile"      {}
--   "ApplyCustomization" { Selection: CustomizationSelection }
--   "SaveSettings"    { Settings: {[string]: any} }
--   "SetDesignation"  { WalkerId: string? (nil = default for new deployments), Designation: string, Classification: string }
--   "ListPads"        {}
--   "IsAdmin"         {}
Remotes.Request = "WalkerRequest"

local CLASSES: { [string]: string } = {
	[Remotes.Command] = "RemoteEvent",
	[Remotes.Aim] = "UnreliableRemoteEvent",
	[Remotes.Fx] = "RemoteEvent",
	[Remotes.Notify] = "RemoteEvent",
	[Remotes.Request] = "RemoteFunction",
}

local folderCache: Folder? = nil

function Remotes.InitServer(): Folder
	assert(RunService:IsServer(), "Remotes.InitServer is server-only")
	local folder = ReplicatedStorage:FindFirstChild(Remotes.FolderName)
	if not folder then
		local created = Instance.new("Folder")
		created.Name = Remotes.FolderName
		created.Parent = ReplicatedStorage
		folder = created
	end
	for name, className in CLASSES do
		if not (folder :: Folder):FindFirstChild(name) then
			local remote = Instance.new(className)
			remote.Name = name
			remote.Parent = folder
		end
	end
	folderCache = folder :: Folder
	return folder :: Folder
end

local function getFolder(): Folder
	if folderCache then
		return folderCache
	end
	local folder = ReplicatedStorage:WaitForChild(Remotes.FolderName) :: Folder
	folderCache = folder
	return folder
end

function Remotes.GetEvent(name: string): RemoteEvent
	return getFolder():WaitForChild(name) :: RemoteEvent
end

function Remotes.GetUnreliable(name: string): UnreliableRemoteEvent
	return getFolder():WaitForChild(name) :: UnreliableRemoteEvent
end

function Remotes.GetFunction(name: string): RemoteFunction
	return getFolder():WaitForChild(name) :: RemoteFunction
end

return Remotes
