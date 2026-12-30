--!strict
-- Pure view-model for the in-flight interfaces: turns a WalkerQuery snapshot
-- (+ the server clock) into status texts, tones, button enable rules and the
-- active emergency list. Everything here mirrors the server's rules
-- (VehicleState capability checks, ShieldModel.CanActivate, op-mode tables)
-- so a button is disabled - with the server's reason - exactly when pressing
-- it would be refused. No instances are touched; see tests/ui.spec.luau.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Config = require(Shared:WaitForChild("Config"))
local VehicleState = require(Shared:WaitForChild("State"):WaitForChild("VehicleState"))
local ComponentModel = require(Shared:WaitForChild("Sim"):WaitForChild("ComponentModel"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))
local Theme = require(Shared:WaitForChild("Ui"):WaitForChild("Theme"))
local Format = require(script.Parent.Parent.Format)

type Snapshot = WalkerQuery.Snapshot
type Effects = ComponentModel.Effects

local Status = {}

-- Semantic colour of a status value (mapped to Theme colours by ToneColor).
export type Tone = "Good" | "Warning" | "Danger" | "Primary" | "Shield" | "Dim" | "Text"

export type OpModeRules = {
	Weapons: boolean,
	Shield: boolean,
	Scan: boolean,
	Movement: boolean,
	DamageEnabled: boolean,
	SpeedMultiplier: number,
}

function Status.ToneColor(tone: Tone): Color3
	if tone == "Good" then
		return Theme.Colors.Good
	elseif tone == "Warning" then
		return Theme.Colors.Warning
	elseif tone == "Danger" then
		return Theme.Colors.Danger
	elseif tone == "Shield" then
		return Theme.Colors.Shield
	elseif tone == "Dim" then
		return Theme.Colors.TextDim
	elseif tone == "Text" then
		return Theme.Colors.Text
	end
	return Theme.Colors.Primary
end

-- Rules of an operational mode (unknown names fall back to the default mode).
function Status.OpMode(mode: string): OpModeRules
	local rules = (Config.OpModes :: any)[mode]
	if type(rules) == "table" and type(rules.Weapons) == "boolean" then
		return rules :: OpModeRules
	end
	return (Config.OpModes :: any)[Config.OpModes.Default] :: OpModeRules
end

-- Names of the op modes that allow a capability ("Scan" -> "RECON / TRAINING").
function Status.ModesAllowing(capability: string): string
	local names = {}
	for _, mode in Config.OpModes.Order do
		local rules = (Config.OpModes :: any)[mode]
		if type(rules) == "table" and rules[capability] == true then
			table.insert(names, string.upper(mode))
		end
	end
	return table.concat(names, " / ")
end

-- Condition of one component, 0..1, from the replicated attributes.
function Status.Fraction(s: Snapshot, component: string): number
	local max = s.HealthMax[component] or 0
	if max <= 0 then
		return 0
	end
	return math.clamp((s.Health[component] or 0) / max, 0, 1)
end

-- Index (1-based) of a movement mode in Config.Movement.ModeOrder.
function Status.ModeIndex(mode: string): number
	for i, name in Config.Movement.ModeOrder do
		if name == mode then
			return i
		end
	end
	return 1
end

local RUNNING_POWER: { [string]: boolean } = { STARTING = true, OPERATIONAL = true, SHUTTING_DOWN = true }

-- Colour of the composite display state.
function Status.StateTone(state: string): Tone
	if state == "EMERGENCY" or state == "OVERHEATING" or state == "DESTROYED" then
		return "Danger"
	elseif state == "DAMAGED" or state == "STARTING" or state == "SHUTTING_DOWN" or state == "DEPLOYING" or state == "STOWING" then
		return "Warning"
	elseif state == "STANDBY" or state == "STORED" then
		return "Text"
	end
	return "Good"
end

-- Tone of an engine temperature.
function Status.TempTone(celsius: number): Tone
	if celsius >= Config.Engine.OverheatTemp then
		return "Danger"
	elseif celsius >= Config.Engine.WarningTemp then
		return "Warning"
	end
	return "Primary"
end

-- Engine temperature as a 0..1 gauge from ambient to the emergency shutdown point.
function Status.TempFraction(celsius: number): number
	local lo, hi = Config.Engine.AmbientTemp, Config.Engine.CriticalTemp
	return math.clamp((celsius - lo) / (hi - lo), 0, 1)
end

function Status.Engine(s: Snapshot, now: number): (string, Tone)
	if s.Power == "DESTROYED" then
		return "DESTROYED", "Danger"
	end
	if Status.Fraction(s, "Engine") <= 0 then
		return "FAILED", "Danger"
	end
	if s.Power == "STARTING" then
		return "STARTING", "Warning"
	elseif s.Power == "SHUTTING_DOWN" then
		return "SHUTTING DOWN", "Warning"
	elseif s.Power == "OPERATIONAL" then
		if s.EngineTemp >= Config.Engine.CriticalTemp then
			return "CRITICAL TEMP", "Danger"
		elseif s.EngineTemp >= Config.Engine.OverheatTemp then
			return "OVERHEATING", "Danger"
		elseif s.EngineTemp >= Config.Engine.WarningTemp then
			return "HIGH TEMP", "Warning"
		end
		return "ONLINE", "Good"
	end
	if now < s.EngineRestartAt then
		return "LOCKOUT " .. Format.Seconds(s.EngineRestartAt - now), "Warning"
	end
	return "OFFLINE", "Dim"
end

function Status.Weapon(s: Snapshot, now: number): (string, Tone)
	local condition = Status.Fraction(s, "Weapon")
	if s.Power == "DESTROYED" or condition <= 0 then
		return "OFFLINE", "Danger"
	end
	if s.Power ~= "OPERATIONAL" then
		return "OFFLINE", "Dim"
	end
	if not Status.OpMode(s.OpMode).Weapons then
		return "SAFE", "Warning"
	end
	if now < s.WeaponJammedUntil then
		return "JAMMED", "Danger"
	end
	if s.Overheated then
		return "OVERHEATED", "Danger"
	end
	if s.Heat >= 0.75 then
		return "HOT", "Warning"
	end
	if condition < Config.Components.CriticalThreshold then
		return "DEGRADED", "Warning"
	end
	return "READY", "Good"
end

function Status.Shield(s: Snapshot, now: number): (string, Tone)
	if s.ShieldFailed or Status.Fraction(s, "ShieldGenerator") <= 0 then
		return "FAILED", "Danger"
	end
	if s.ShieldActive then
		return "ACTIVE", "Shield"
	end
	if s.Power ~= "OPERATIONAL" then
		return "OFFLINE", "Dim"
	end
	if not Status.OpMode(s.OpMode).Shield then
		return "UNAVAILABLE", "Dim"
	end
	if now < s.ShieldCooldownUntil then
		if s.ShieldEnergy < Config.Shield.MinActivateEnergy then
			return "DEPLETED", "Danger"
		end
		return "COOLDOWN", "Warning"
	end
	if s.ShieldEnergy < s.ShieldMax - 0.5 then
		return "RECHARGING", "Warning"
	end
	return "READY", "Good"
end

-- Jump readiness: text and whether a jump would be accepted right now.
function Status.Jump(s: Snapshot, now: number, effects: Effects?): (string, boolean)
	local e = effects or ComponentModel.Effects(s.Health)
	if s.Power == "DESTROYED" then
		return "DESTROYED", false
	end
	if s.Power ~= "OPERATIONAL" then
		return "ENGINE OFFLINE", false
	end
	if e.EngineFailed then
		return "ENGINE FAILURE", false
	end
	if not e.JumpAvailable then
		return "LEG DAMAGE", false
	end
	if s.Motion == "JUMP_PREP" then
		return "LAUNCHING", false
	elseif s.Motion == "AIRBORNE" then
		return "AIRBORNE", false
	elseif s.Motion == "LANDING" then
		return "LANDING", false
	end
	if not VehicleState.CanStartJump(s.Power, s.Motion) then
		return "UNAVAILABLE", false
	end
	if not Status.OpMode(s.OpMode).Movement then
		return "MOVEMENT LOCKED", false
	end
	if s.EngineTemp >= Config.Engine.CriticalTemp then
		return "ENGINE CRITICAL", false
	end
	if now < s.JumpReadyAt then
		return "COOLDOWN " .. Format.Seconds(s.JumpReadyAt - now), false
	end
	return "READY", true
end

-- 0..1 recharge of the jump cooldown (1 = ready).
function Status.JumpCharge(s: Snapshot, now: number): number
	local remaining = s.JumpReadyAt - now
	if remaining <= 0 then
		return 1
	end
	return 1 - math.clamp(remaining / math.max(Config.Jump.Cooldown, 1e-3), 0, 1)
end

function Status.Scan(s: Snapshot, now: number): (string, Tone)
	if now < s.ScanUntil then
		return "SCANNING " .. Format.Seconds(s.ScanUntil - now), "Primary"
	end
	if not Status.OpMode(s.OpMode).Scan then
		return "UNAVAILABLE", "Dim"
	end
	if s.Power ~= "OPERATIONAL" then
		return "OFFLINE", "Dim"
	end
	if now < s.ScanReadyAt then
		return "RECHARGING " .. Format.Seconds(s.ScanReadyAt - now), "Warning"
	end
	return "READY", "Good"
end

------------------------------------------------------------------------------
-- Cockpit button rules
------------------------------------------------------------------------------

export type ButtonContext = {
	CameraMode: string?, -- "External" | "Cockpit"
	MenuOpen: boolean,
	DiagnosticsOpen: boolean,
}

export type ButtonRule = {
	Enabled: boolean,
	Active: boolean,
	Label: string,
	Reason: string?, -- why the button is disabled (shown on hover)
	Hint: string, -- what the button does
}

-- InputController action names, in the order the cockpit panel shows them.
Status.ButtonOrder = { "Engine", "CycleMode", "Crouch", "Jump", "Shield", "Scan", "Camera", "Exit", "Diagnostics", "Menu" }

local function rule(enabled: boolean, active: boolean, label: string, reason: string?, hint: string): ButtonRule
	return {
		Enabled = enabled,
		Active = active,
		Label = label,
		Reason = if enabled then nil else (reason or "UNAVAILABLE"),
		Hint = hint,
	}
end

local function engineRule(s: Snapshot, now: number): ButtonRule
	local power = s.Power
	if power == "DESTROYED" then
		return rule(false, false, "ENGINE", "WALKER DESTROYED", "ENGINE")
	elseif power == "OPERATIONAL" then
		if VehicleState.IsAirborne(s.Motion) then
			return rule(false, true, "ENGINE STOP", "CANNOT SHUT DOWN WHILE AIRBORNE", "STOP ENGINE")
		end
		return rule(true, true, "ENGINE STOP", nil, "STOP ENGINE")
	elseif power == "STARTING" then
		return rule(false, true, "ENGINE STOP", "STARTUP SEQUENCE IN PROGRESS", "STOP ENGINE")
	elseif power == "SHUTTING_DOWN" then
		return rule(false, false, "ENGINE START", "SHUTDOWN SEQUENCE IN PROGRESS", "START ENGINE")
	elseif power == "STANDBY" then
		if Status.Fraction(s, "Engine") < Config.Engine.MinStartCondition then
			return rule(false, false, "ENGINE START", "ENGINE FAILURE - REPAIR REQUIRED", "START ENGINE")
		end
		if now < s.EngineRestartAt then
			return rule(false, false, "ENGINE START", "RESTART LOCKOUT " .. Format.Seconds(s.EngineRestartAt - now), "START ENGINE")
		end
		return rule(true, false, "ENGINE START", nil, "START ENGINE")
	end
	return rule(false, false, "ENGINE START", "WALKER " .. Format.StateLabel(power), "START ENGINE")
end

function Status.ButtonRules(s: Snapshot, now: number, ctx: ButtonContext, effects: Effects?): { [string]: ButtonRule }
	local e = effects or ComponentModel.Effects(s.Health)
	local power = s.Power
	local destroyed = power == "DESTROYED"
	local running = power == "OPERATIONAL"
	local airborne = VehicleState.IsAirborne(s.Motion) or s.Motion == "LANDING"
	local op = Status.OpMode(s.OpMode)
	local opLabel = Format.OpModeLabel(s.OpMode)
	local rules: { [string]: ButtonRule } = {}

	rules.Engine = engineRule(s, now)

	-- Gait mode
	do
		local label = "MODE " .. Format.ModeShort(s.MoveMode)
		local reason: string? = nil
		if destroyed then
			reason = "WALKER DESTROYED"
		elseif not running then
			reason = "ENGINE OFFLINE"
		elseif not op.Movement then
			reason = "MOVEMENT LOCKED IN " .. opLabel .. " MODE"
		end
		rules.CycleMode = rule(reason == nil, false, label, reason, "CYCLE GAIT MODE")
	end

	-- Crouch (standing back up is always allowed while running)
	do
		local reason: string? = nil
		if destroyed then
			reason = "WALKER DESTROYED"
		elseif not running then
			reason = "ENGINE OFFLINE"
		elseif airborne then
			reason = "AIRBORNE"
		elseif not op.Movement and not s.Crouch then
			reason = "MOVEMENT LOCKED IN " .. opLabel .. " MODE"
		end
		rules.Crouch = rule(reason == nil, s.Crouch, "CROUCH", reason, if s.Crouch then "STAND UP" else "CROUCH")
	end

	-- Jump
	do
		local text, ready = Status.Jump(s, now, e)
		rules.Jump = rule(ready, s.Motion == "JUMP_PREP" or s.Motion == "AIRBORNE", "JUMP", if ready then nil else "JUMP " .. text, "JUMP")
	end

	-- Shield (lowering an active shield is always accepted)
	do
		if s.ShieldActive then
			rules.Shield = rule(true, true, "SHIELD ON", nil, "LOWER SHIELD")
		else
			local reason: string? = nil
			if destroyed then
				reason = "WALKER DESTROYED"
			elseif s.ShieldFailed or e.ShieldFailed then
				reason = "SHIELD GENERATOR FAILURE"
			elseif not running then
				reason = "ENGINE OFFLINE"
			elseif not op.Shield then
				reason = "SHIELD UNAVAILABLE IN " .. opLabel .. " MODE"
			elseif now < s.ShieldCooldownUntil then
				reason = "SHIELD RECHARGING " .. Format.Seconds(s.ShieldCooldownUntil - now)
			elseif s.ShieldEnergy < Config.Shield.MinActivateEnergy then
				reason = "INSUFFICIENT SHIELD ENERGY"
			end
			rules.Shield = rule(reason == nil, false, "SHIELD OFF", reason, "RAISE SHIELD")
		end
	end

	-- Sensor scan
	do
		local scanning = now < s.ScanUntil
		local reason: string? = nil
		if destroyed then
			reason = "WALKER DESTROYED"
		elseif not op.Scan then
			reason = "SCAN REQUIRES " .. Status.ModesAllowing("Scan") .. " MODE"
		elseif not running then
			reason = "ENGINE OFFLINE"
		elseif scanning then
			reason = "SCAN IN PROGRESS"
		elseif now < s.ScanReadyAt then
			reason = "SCAN RECHARGING " .. Format.Seconds(s.ScanReadyAt - now)
		end
		rules.Scan = rule(reason == nil, scanning, "SCAN", reason, "SENSOR SCAN")
	end

	-- Camera (local only, always available while piloting)
	do
		local cockpit = ctx.CameraMode == "Cockpit"
		rules.Camera = rule(true, cockpit, if cockpit then "CAM CKPT" else "CAM EXT", nil, "SWITCH CAMERA")
	end

	-- Exit: the pilot lock holds until the engine is fully offline.
	do
		local reason: string? = nil
		if not VehicleState.CanPilotExit(power) then
			if power == "OPERATIONAL" or power == "STARTING" then
				reason = "SHUT DOWN THE ENGINE BEFORE EXITING"
			elseif power == "SHUTTING_DOWN" then
				reason = "WAIT FOR SHUTDOWN TO COMPLETE"
			else
				reason = "EXIT UNAVAILABLE - " .. Format.StateLabel(power)
			end
		end
		rules.Exit = rule(reason == nil, false, "EXIT", reason, "EXIT WALKER")
	end

	rules.Diagnostics = rule(true, ctx.DiagnosticsOpen, "DIAG", nil, "DIAGNOSTICS")
	rules.Menu = rule(true, ctx.MenuOpen, "MENU", nil, "OPEN MENU")
	return rules
end

------------------------------------------------------------------------------
-- Emergency list
------------------------------------------------------------------------------

export type Severity = "Critical" | "Warning"
export type Alert = { Code: string, Text: string, Severity: Severity }
export type AlertLevel = "None" | "Warning" | "Critical" | "Emergency"

-- Display order inside a severity band (most serious first).
local ALERT_ORDER = {
	"DESTROYED",
	"CRITICAL_DAMAGE",
	"ENGINE_FAILURE",
	"ENGINE_CRITICAL",
	"OVERHEAT",
	"COCKPIT_FAILURE",
	"WEAPON_OFFLINE",
	"SHIELD_FAILURE",
	"LEFT_LEG_FAILURE",
	"RIGHT_LEG_FAILURE",
	"LEFT_LEG_DAMAGED",
	"RIGHT_LEG_DAMAGED",
	"WEAPON_DAMAGED",
	"SHIELD_DAMAGED",
	"COCKPIT_DAMAGED",
	"ENGINE_HOT",
	"WEAPON_OVERHEATED",
}
local ORDER_INDEX: { [string]: number } = {}
for i, code in ALERT_ORDER do
	ORDER_INDEX[code] = i
end

-- Component damage (not failure) codes are warnings; everything else the
-- server flags is critical.
local WARNING_CODES: { [string]: boolean } = {
	LEFT_LEG_DAMAGED = true,
	RIGHT_LEG_DAMAGED = true,
	WEAPON_DAMAGED = true,
	SHIELD_DAMAGED = true,
	COCKPIT_DAMAGED = true,
}

-- Active alerts for the walker: the server's EmergencyFlags (codes computed
-- from real component health, see ComponentModel.EmergencyFlags) plus thermal
-- warnings derived from the replicated temperatures. Never lists a system that
-- is functioning normally.
function Status.Alerts(s: Snapshot): { Alert }
	local out: { Alert } = {}
	local seen: { [string]: boolean } = {}
	local function push(code: string, text: string, severity: Severity)
		if seen[code] then
			return
		end
		seen[code] = true
		table.insert(out, { Code = code, Text = text, Severity = severity })
	end

	if s.Power == "DESTROYED" then
		push("DESTROYED", "WALKER DESTROYED", "Critical")
	end
	for _, raw in s.EmergencyFlags do
		local code = (string.gsub(raw, "%s+", ""))
		if code ~= "" then
			push(code, ComponentModel.FlagText(code), if WARNING_CODES[code] then "Warning" else "Critical")
		end
	end
	if RUNNING_POWER[s.Power] then
		if s.EngineTemp >= Config.Engine.OverheatTemp then
			push("OVERHEAT", ComponentModel.FlagText("OVERHEAT"), "Critical")
		elseif s.EngineTemp >= Config.Engine.WarningTemp then
			push("ENGINE_HOT", "ENGINE TEMPERATURE HIGH", "Warning")
		end
	end
	if s.Overheated and s.Power ~= "DESTROYED" and Status.Fraction(s, "Weapon") > 0 then
		push("WEAPON_OVERHEATED", "WEAPON OVERHEATED", "Warning")
	end

	table.sort(out, function(a: Alert, b: Alert): boolean
		if a.Severity ~= b.Severity then
			return a.Severity == "Critical"
		end
		local ia = ORDER_INDEX[a.Code] or math.huge
		local ib = ORDER_INDEX[b.Code] or math.huge
		if ia ~= ib then
			return ia < ib
		end
		return a.Code < b.Code
	end)
	return out
end

function Status.AlertLevel(s: Snapshot, alerts: { Alert }): AlertLevel
	if s.Power == "DESTROYED" or (s.Emergency and RUNNING_POWER[s.Power]) then
		return "Emergency"
	end
	if #alerts == 0 then
		return if s.Emergency then "Critical" else "None"
	end
	for _, alert in alerts do
		if alert.Severity == "Critical" then
			return "Critical"
		end
	end
	return "Warning"
end

return Status
