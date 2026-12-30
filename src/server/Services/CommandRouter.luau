--!strict
-- Owns the client -> server remotes (ARCHITECTURE section 6). For every call:
--   1. per-player token buckets (Config.Network; Fire has its own bucket sized
--      to the weapon's fire rate, aim updates another),
--   2. argument validation with Net/Guard via Data/RouterRules (unknown
--      commands/requests refused, undocumented fields dropped),
--   3. authority: the caller must be the pilot of the walker it names,
--   4. dispatch to the owning service inside pcall; a failing handler is logged
--      server-side and never reaches the client as an error.
-- Pilot command refusals come back as a "Warning" notice (identical notices are
-- suppressed for a second so a held key cannot flood the HUD). Requests always
-- return { Ok, Error, Data }.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Remotes = require(Shared.Net.Remotes)
local RateLimiter = require(Shared.Net.RateLimiter)
local Maid = require(Shared.Util.Maid)
local RouterRules = require(script.Parent.Data.RouterRules)

type Args = RouterRules.Args
type Response = { Ok: boolean, Error: string?, Data: any? }
type Handler = (Player, Args) -> (boolean, string?, any?)

local CommandRouter = {}

local NOTICE_WINDOW = 1 -- seconds identical notices are suppressed
local LOG_WINDOW = 5 -- seconds identical server log lines per player are suppressed
local REQUEST_TOTAL_SCALE = 3 -- all requests together: 3x the per-request bucket

local N = Config.Network
local services: { [string]: any } = {}
local notifyRemote: RemoteEvent? = nil
local maid = Maid.new()

local fireCapacity, fireRefill = RouterRules.FireBucket()
local aimCapacity, aimRefill = RouterRules.AimBucket()
local commandLimiter = RateLimiter.new(N.CommandBurst, N.CommandRefill)
local fireLimiter = RateLimiter.new(fireCapacity, fireRefill)
local aimLimiter = RateLimiter.new(aimCapacity, aimRefill)
local requestLimiter = RateLimiter.new(N.RequestBurst, N.RequestRefill) -- per request name
local requestTotalLimiter = RateLimiter.new(N.RequestBurst * REQUEST_TOTAL_SCALE, N.RequestRefill * REQUEST_TOTAL_SCALE)
local noticeGate = RouterRules.NoticeGate(NOTICE_WINDOW)
local logGate = RouterRules.NoticeGate(LOG_WINDOW)

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

local function sendNotice(player: Player, text: string, level: string)
	local remote = notifyRemote
	if remote and player.Parent == Players and noticeGate:Allow(player, text) then
		remote:FireClient(player, "Notice", { Text = text, Level = level })
	end
end

local function logOnce(player: Player, text: string)
	if logGate:Allow(player, text) then
		warn("[Walker] " .. text)
	end
end

------------------------------------------------------------------------------
-- Pilot commands (Remotes.Command)
------------------------------------------------------------------------------

local function onCommand(player: Player, walkerId: any, command: any, args: any)
	-- Rate limit before any other work so spam costs as little as possible.
	local isFire = command == "Fire"
	local limiter = if isFire then fireLimiter else commandLimiter
	if not limiter:Consume(player, if isFire then "Fire" else "Command") then
		if not isFire then
			sendNotice(player, "COMMAND RATE LIMITED", "Warning")
		end
		return
	end

	local call, invalid = RouterRules.ValidateCommand(walkerId, command, args)
	if not call then
		-- Our own client never sends malformed commands; do not help a forger.
		logOnce(player, string.format("Rejected command from %s: %s", player.Name, tostring(invalid)))
		return
	end

	local registry = services.WalkerRegistry
	local record = if registry then registry.Get(call.WalkerId) else nil
	if not record then
		sendNotice(player, "WALKER NOT FOUND", "Warning")
		return
	end
	if record.Pilot ~= player then
		sendNotice(player, "YOU ARE NOT THE PILOT OF THIS WALKER", "Warning")
		return
	end

	local vehicle = services.VehicleController
	if not vehicle then
		sendNotice(player, "VEHICLE CONTROL UNAVAILABLE", "Critical")
		return
	end
	local ok, accepted, refusal = pcall(vehicle.HandleCommand, player, record, call.Command, call.Args)
	if not ok then
		logOnce(player, string.format("Command %s from %s failed: %s", call.Command, player.Name, tostring(accepted)))
		sendNotice(player, "COMMAND FAILED", "Warning")
		return
	end
	if accepted == false and type(refusal) == "string" and #refusal > 0 then
		sendNotice(player, refusal, "Warning")
	end
end

------------------------------------------------------------------------------
-- Gun aim (Remotes.Aim, unreliable)
------------------------------------------------------------------------------

local function onAim(player: Player, walkerId: any, yaw: any, pitch: any)
	if not aimLimiter:Consume(player, "Aim") then
		return
	end
	local id, y, p = RouterRules.ValidateAim(walkerId, yaw, pitch)
	if not id or not y or not p then
		return
	end
	local registry = services.WalkerRegistry
	local record = if registry then registry.Get(id) else nil
	if not record or record.Pilot ~= player then
		return
	end
	local vehicle = services.VehicleController
	if not vehicle then
		return
	end
	local ok, err = pcall(vehicle.SetAim, player, record, y, p)
	if not ok then
		logOnce(player, "SetAim failed: " .. tostring(err))
	end
end

------------------------------------------------------------------------------
-- Requests (Remotes.Request)
------------------------------------------------------------------------------

local function serviceOrNil(name: string): any
	return services[name]
end

local HANDLERS: { [string]: Handler } = {
	Deploy = function(player, args)
		local deployment = serviceOrNil("Deployment")
		if not deployment then
			return false, "DEPLOYMENT UNAVAILABLE", nil
		end
		local ok, err = deployment.Deploy(player, args.PadId)
		return ok == true, if ok then nil else (err or "DEPLOYMENT REFUSED"), nil
	end,
	Store = function(player, _args)
		local deployment = serviceOrNil("Deployment")
		if not deployment then
			return false, "DEPLOYMENT UNAVAILABLE", nil
		end
		local ok, err = deployment.Store(player)
		return ok == true, if ok then nil else (err or "STORAGE REFUSED"), nil
	end,
	GetProfile = function(player, _args)
		local stats = serviceOrNil("Stats")
		if not stats then
			return false, "STATISTICS UNAVAILABLE", nil
		end
		return true, nil, stats.ProfileData(player)
	end,
	ApplyCustomization = function(player, args)
		local customization = serviceOrNil("Customization")
		if not customization then
			return false, "CUSTOMIZATION UNAVAILABLE", nil
		end
		return customization.HandleApply(player, args.Selection)
	end,
	SaveSettings = function(player, args)
		local settings = serviceOrNil("SettingsService")
		if not settings then
			return false, "SETTINGS UNAVAILABLE", nil
		end
		return settings.HandleSave(player, args.Settings)
	end,
	SetDesignation = function(player, args)
		local admin = serviceOrNil("Admin")
		if not admin then
			return false, "ADMINISTRATION UNAVAILABLE", nil
		end
		return admin.SetDesignation(player, args)
	end,
	ListPads = function(_player, _args)
		local deployment = serviceOrNil("Deployment")
		if not deployment then
			return false, "DEPLOYMENT UNAVAILABLE", nil
		end
		local pads = deployment.Pads()
		return true, nil, if type(pads) == "table" then pads else {}
	end,
	IsAdmin = function(player, _args)
		local admin = serviceOrNil("Admin")
		return true, nil, admin ~= nil and admin.IsAdmin(player) == true
	end,
	Lessons = function(player, _args)
		local mission = serviceOrNil("Mission")
		if not mission then
			return false, "TRAINING UNAVAILABLE", nil
		end
		local lessons = mission.Lessons(player)
		return true, nil, if type(lessons) == "table" then lessons else {}
	end,
}

local function handleRequest(player: Player, name: any, args: any): Response
	if not requestTotalLimiter:Consume(player, "All") then
		return { Ok = false, Error = "TOO MANY REQUESTS" }
	end
	local call, invalid = RouterRules.ValidateRequest(name, args)
	if not call then
		return { Ok = false, Error = invalid or "INVALID REQUEST" }
	end
	if not requestLimiter:Consume(player, call.Name) then
		return { Ok = false, Error = "TOO MANY REQUESTS" }
	end
	local handler = HANDLERS[call.Name]
	if not handler then
		return { Ok = false, Error = "UNKNOWN REQUEST" }
	end
	local ok, success, err, data = pcall(handler, player, call.Args)
	if not ok then
		logOnce(player, string.format("Request %s from %s failed: %s", call.Name, player.Name, tostring(success)))
		return { Ok = false, Error = "SERVER ERROR" }
	end
	if success then
		return { Ok = true, Data = data }
	end
	return { Ok = false, Error = if type(err) == "string" then err else "REQUEST REFUSED" }
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

function CommandRouter.Init(registry: { [string]: any })
	services = registry
end

function CommandRouter.Start()
	notifyRemote = Remotes.GetEvent(Remotes.Notify)

	maid:Add(Remotes.GetEvent(Remotes.Command).OnServerEvent:Connect(function(player: Player, walkerId: any, command: any, args: any)
		local ok, err = pcall(onCommand, player, walkerId, command, args)
		if not ok then
			logOnce(player, "Command router error: " .. tostring(err))
		end
	end))

	maid:Add(Remotes.GetUnreliable(Remotes.Aim).OnServerEvent:Connect(function(player: Player, walkerId: any, yaw: any, pitch: any)
		local ok, err = pcall(onAim, player, walkerId, yaw, pitch)
		if not ok then
			logOnce(player, "Aim router error: " .. tostring(err))
		end
	end))

	local requestRemote = Remotes.GetFunction(Remotes.Request)
	requestRemote.OnServerInvoke = function(player: Player, name: any, args: any): any
		local ok, result = pcall(handleRequest, player, name, args)
		if not ok then
			logOnce(player, "Request router error: " .. tostring(result))
			return { Ok = false, Error = "SERVER ERROR" }
		end
		return result
	end

	maid:Add(Players.PlayerRemoving:Connect(function(player)
		commandLimiter:Forget(player)
		fireLimiter:Forget(player)
		aimLimiter:Forget(player)
		requestLimiter:Forget(player)
		requestTotalLimiter:Forget(player)
		noticeGate:Forget(player)
		logGate:Forget(player)
	end))
end

return CommandRouter
