--!strict
-- Argument validation for every remote the CommandRouter owns. Remote payloads
-- are untrusted (`any`); these functions turn them into clean, typed values or
-- refuse them with a short reason. Unknown argument keys are dropped so
-- handlers only ever see documented fields. Pure; tests/net.spec.luau.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Guard = require(Shared.Net.Guard)

local RouterRules = {}

RouterRules.MaxIdLength = 64
RouterRules.MaxArgKeys = 16
RouterRules.MaxSettingsKeys = 32
-- Aim angles are radians relative to the hull; anything beyond a full turn is garbage.
RouterRules.MaxAimAngle = 2 * math.pi
-- Fire aim points must be inside the world (studs).
RouterRules.MaxAimDistance = 1e5

export type Args = { [string]: any }
export type CommandCall = { WalkerId: string, Command: string, Args: Args }
export type RequestCall = { Name: string, Args: Args }

-- Pilot commands (Remotes.Command). Each validator receives the raw args table
-- and returns the clean args or nil.
local COMMANDS: { [string]: (any) -> Args? } = {
	Engine = function(raw)
		local on = Guard.Boolean(raw.On)
		return if on == nil then nil else { On = on }
	end,
	MoveMode = function(raw)
		local mode = Guard.OneOf(raw.Mode, Config.Movement.ModeOrder)
		return if mode then { Mode = mode } else nil
	end,
	Crouch = function(raw)
		local on = Guard.Boolean(raw.On)
		return if on == nil then nil else { On = on }
	end,
	Jump = function(_raw)
		return {}
	end,
	Fire = function(raw)
		local aimPoint = Guard.Vector3(raw.AimPoint, RouterRules.MaxAimDistance)
		if not aimPoint then
			return nil
		end
		local lock: string? = nil
		if raw.LockTargetId ~= nil then
			lock = Guard.String(raw.LockTargetId, RouterRules.MaxIdLength)
			if not lock then
				return nil
			end
		end
		return { AimPoint = aimPoint, LockTargetId = lock }
	end,
	Shield = function(raw)
		local on = Guard.Boolean(raw.On)
		return if on == nil then nil else { On = on }
	end,
	Scan = function(_raw)
		return {}
	end,
	Exit = function(_raw)
		return {}
	end,
	OpMode = function(raw)
		local mode = Guard.OneOf(raw.Mode, Config.OpModes.Order)
		return if mode then { Mode = mode } else nil
	end,
	Repair = function(raw)
		local component = Guard.OneOf(raw.Component, Config.Components.Order)
		return if component then { Component = component } else nil
	end,
	LockAchieved = function(raw)
		local id = Guard.String(raw.TargetId, RouterRules.MaxIdLength)
		return if id then { TargetId = id } else nil
	end,
}

RouterRules.Commands = {} :: { string }
for name in COMMANDS do
	table.insert(RouterRules.Commands, name)
end
table.sort(RouterRules.Commands)

function RouterRules.IsCommand(name: any): boolean
	return type(name) == "string" and COMMANDS[name] ~= nil
end

-- Validates (walkerId, command, args) from Remotes.Command.
function RouterRules.ValidateCommand(walkerId: any, command: any, args: any): (CommandCall?, string?)
	local id = Guard.String(walkerId, RouterRules.MaxIdLength)
	if not id then
		return nil, "INVALID WALKER"
	end
	if not RouterRules.IsCommand(command) then
		return nil, "UNKNOWN COMMAND"
	end
	local raw: any = args
	if raw == nil then
		raw = {}
	end
	if not Guard.Table(raw, RouterRules.MaxArgKeys) then
		return nil, "INVALID ARGUMENTS"
	end
	local clean = COMMANDS[command](raw)
	if not clean then
		return nil, "INVALID ARGUMENTS"
	end
	return { WalkerId = id, Command = command, Args = clean }, nil
end

-- Validates (walkerId, yaw, pitch) from Remotes.Aim.
function RouterRules.ValidateAim(walkerId: any, yaw: any, pitch: any): (string?, number?, number?)
	local id = Guard.String(walkerId, RouterRules.MaxIdLength)
	local y = Guard.Number(yaw, -RouterRules.MaxAimAngle, RouterRules.MaxAimAngle)
	local p = Guard.Number(pitch, -RouterRules.MaxAimAngle, RouterRules.MaxAimAngle)
	if not (id and y and p) then
		return nil, nil, nil
	end
	return id, y, p
end

-- Requests (Remotes.Request).
local REQUESTS: { [string]: (any) -> (Args?, string?) } = {
	Deploy = function(raw)
		if raw.PadId == nil then
			return {}, nil
		end
		local pad = Guard.String(raw.PadId, RouterRules.MaxIdLength)
		if not pad then
			return nil, "INVALID PAD"
		end
		return { PadId = pad }, nil
	end,
	Store = function(_raw)
		return {}, nil
	end,
	GetProfile = function(_raw)
		return {}, nil
	end,
	ApplyCustomization = function(raw)
		-- Deep validation is Customization.Validate's job; here only the shape.
		local selection = Guard.Table(raw.Selection, RouterRules.MaxArgKeys)
		if not selection then
			return nil, "INVALID SELECTION"
		end
		return { Selection = selection }, nil
	end,
	SaveSettings = function(raw)
		local settings = Guard.Table(raw.Settings, RouterRules.MaxSettingsKeys)
		if not settings then
			return nil, "INVALID SETTINGS"
		end
		return { Settings = settings }, nil
	end,
	SetDesignation = function(raw)
		local designation = Guard.DesignationText(raw.Designation, Config.Identity.MaxDesignationLength)
		if not designation then
			return nil, "INVALID DESIGNATION"
		end
		local classification = Guard.DesignationText(raw.Classification, Config.Identity.MaxClassificationLength)
		if not classification then
			return nil, "INVALID CLASSIFICATION"
		end
		local walkerId: string? = nil
		if raw.WalkerId ~= nil then
			walkerId = Guard.String(raw.WalkerId, RouterRules.MaxIdLength)
			if not walkerId then
				return nil, "INVALID WALKER"
			end
		end
		return { WalkerId = walkerId, Designation = designation, Classification = classification }, nil
	end,
	ListPads = function(_raw)
		return {}, nil
	end,
	IsAdmin = function(_raw)
		return {}, nil
	end,
	Lessons = function(_raw)
		return {}, nil
	end,
}

RouterRules.Requests = {} :: { string }
for name in REQUESTS do
	table.insert(RouterRules.Requests, name)
end
table.sort(RouterRules.Requests)

function RouterRules.IsRequest(name: any): boolean
	return type(name) == "string" and REQUESTS[name] ~= nil
end

-- Validates (name, args) from Remotes.Request.
function RouterRules.ValidateRequest(name: any, args: any): (RequestCall?, string?)
	if not RouterRules.IsRequest(name) then
		return nil, "UNKNOWN REQUEST"
	end
	local raw: any = args
	if raw == nil then
		raw = {}
	end
	if not Guard.Table(raw, RouterRules.MaxArgKeys) then
		return nil, "INVALID ARGUMENTS"
	end
	local clean, reason = REQUESTS[name](raw)
	if not clean then
		return nil, reason or "INVALID ARGUMENTS"
	end
	return { Name = name, Args = clean }, nil
end

-- Token bucket for Fire commands, sized to the weapon's fire rate: a short
-- burst of 3 shots, refilled 25 % faster than FireInterval allows (network
-- jitter). The weapon's own cooldown is enforced by Combat.
function RouterRules.FireBucket(): (number, number)
	return 3, (1 / Config.Weapon.FireInterval) * 1.25
end

-- Token bucket for aim updates: clients send at AimSendRate Hz.
function RouterRules.AimBucket(): (number, number)
	local rate = Config.Network.AimSendRate
	return rate, rate * 1.5
end

------------------------------------------------------------------------------
-- Notice de-duplication: identical notices to the same player inside `window`
-- seconds are suppressed (a held key must not flood the HUD).
------------------------------------------------------------------------------

local NoticeGate = {}
NoticeGate.__index = NoticeGate

export type NoticeGate = typeof(setmetatable(
	{} :: { Window: number, Clock: () -> number, Last: { [any]: { Text: string, At: number } } },
	NoticeGate
))

function RouterRules.NoticeGate(window: number, clock: (() -> number)?): NoticeGate
	return setmetatable({ Window = window, Clock = clock or os.clock, Last = {} }, NoticeGate)
end

function NoticeGate.Allow(self: NoticeGate, owner: any, text: string): boolean
	local now = self.Clock()
	local last = self.Last[owner]
	if last and last.Text == text and now - last.At < self.Window then
		return false
	end
	self.Last[owner] = { Text = text, At = now }
	return true
end

function NoticeGate.Forget(self: NoticeGate, owner: any)
	self.Last[owner] = nil
end

return RouterRules
