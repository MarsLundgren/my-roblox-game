--!strict
-- Client side of the remote contract (see shared Net/Remotes). All client
-- modules talk to the server through this module only.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Remotes = require(Shared:WaitForChild("Net"):WaitForChild("Remotes"))
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))
local Config = require(Shared:WaitForChild("Config"))

local Net = {}

export type Response = { Ok: boolean, Error: string?, Data: any? }

-- Fired with (kind: string, data: {[string]: any}) for every WalkerFx broadcast.
Net.Fx = Signal.new()
-- Fired with (kind: string, data: {[string]: any}) for WalkerNotify messages to this player.
Net.Notify = Signal.new()

local commandRemote: RemoteEvent? = nil
local aimRemote: UnreliableRemoteEvent? = nil
local requestRemote: RemoteFunction? = nil
local lastAimSent = 0
local started = false

function Net.Start()
	if started then
		return
	end
	started = true
	commandRemote = Remotes.GetEvent(Remotes.Command)
	aimRemote = Remotes.GetUnreliable(Remotes.Aim)
	requestRemote = Remotes.GetFunction(Remotes.Request)
	Remotes.GetEvent(Remotes.Fx).OnClientEvent:Connect(function(kind: any, data: any)
		if type(kind) == "string" and type(data) == "table" then
			Net.Fx:Fire(kind, data)
		end
	end)
	Remotes.GetEvent(Remotes.Notify).OnClientEvent:Connect(function(kind: any, data: any)
		if type(kind) == "string" and type(data) == "table" then
			Net.Notify:Fire(kind, data)
		end
	end)
end

-- Sends a pilot command for `walkerId` (see Remotes.Command for the list).
function Net.Command(walkerId: string, command: string, args: { [string]: any }?)
	if commandRemote then
		commandRemote:FireServer(walkerId, command, args or {})
	end
end

-- Sends gun aim (radians relative to the hull). Throttled to Config.Network.AimSendRate.
function Net.Aim(walkerId: string, yaw: number, pitch: number, force: boolean?)
	local now = os.clock()
	if not force and now - lastAimSent < 1 / Config.Network.AimSendRate then
		return
	end
	lastAimSent = now
	if aimRemote then
		aimRemote:FireServer(walkerId, yaw, pitch)
	end
end

-- Request/response call. Yields. Never throws; failures come back as Ok = false.
function Net.Request(name: string, args: { [string]: any }?): Response
	local remote = requestRemote
	if not remote then
		return { Ok = false, Error = "NOT CONNECTED" }
	end
	local ok, result = pcall(function()
		return remote:InvokeServer(name, args or {})
	end)
	if not ok then
		return { Ok = false, Error = "REQUEST FAILED" }
	end
	if type(result) ~= "table" then
		return { Ok = false, Error = "INVALID RESPONSE" }
	end
	return {
		Ok = result.Ok == true,
		Error = if type(result.Error) == "string" then result.Error else nil,
		Data = result.Data,
	}
end

return Net
