--!strict
-- Authoritative pilot statistics and experience (ARCHITECTURE "Statistics ownership").
--
-- Stats is the only module that counts piloting time, distance, jumps, engine
-- starts, shots, hits, damage, targets destroyed, walkers destroyed and times
-- destroyed: it listens to VehicleController.Events and Combat.Events, which
-- fire only for server-observed events. Mission (lessons, repairs) and
-- Deployment (deployments) call Stats.Add / Stats.Award directly. Clients can
-- never send statistics or XP.
--
-- XP awards go through Data/AwardLedger (known kinds only, dedupe keys,
-- cooldowns, rate ceilings). Pilot-minute XP is paid per full minute with the
-- engine online AND some activity (movement, shots or jumps) in that minute, so
-- idling in the seat earns piloting time but no XP.
--
-- Clients get their profile through Notify "Profile" (debounced) and the
-- GetProfile request, both built by Stats.ProfileData.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Attributes = require(Shared.Attributes)
local Config = require(Shared.Config)
local Experience = require(Shared.Sim.Experience)
local Remotes = require(Shared.Net.Remotes)
local Maid = require(Shared.Util.Maid)
local AwardLedger = require(script.Parent.Data.AwardLedger)
local ProfileSchema = require(script.Parent.Data.ProfileSchema)

type Profile = ProfileSchema.Profile

local Stats = {}

local PUSH_MIN_INTERVAL = 1 -- seconds between two profile pushes to one pilot
local PUSH_CONTINUOUS_DELAY = 5 -- distance/time updates are batched this long
local PILOT_FLUSH_INTERVAL = 5 -- seconds between piloting-time flushes
local PILOT_MINUTE = 60
local ACTIVITY_DISTANCE = 1 -- studs moved in one report that count as activity
local MAX_AMOUNT_PER_ADD = 1e6 -- sanity ceiling for a single Add
local MAX_DAMAGE_PER_EVENT = Config.Weapon.Damage * 10
local DISTANCE_TOLERANCE = 1.1 -- slack on MaxDistancePerSecond for timer jitter
local TALLY_STATS = { TargetsDestroyed = true, WalkersDestroyed = true }

type Session = {
	Started: number, -- os.time()
	Counters: { [string]: number }, -- per-session deltas of every stat + "XP"
	Ledger: AwardLedger.Ledger,
	PilotRecord: any?, -- walker record being piloted
	PilotSince: number, -- os.clock() of the last piloting flush
	ActiveSeconds: number, -- engine-online seconds towards the next PilotMinute award
	ActiveInMinute: boolean, -- moved / fired / jumped during the current minute
	DistanceCarry: number, -- studs towards the next DistancePer100 award
	LastMovedAt: number?, -- os.clock() of the last Moved report
	PushDue: number?, -- os.clock() when a profile push is due
	LastPushAt: number,
	Closed: boolean,
}

type TargetLife = { Id: number, Claimed: boolean, Maid: Maid.Maid }

local services: { [string]: any } = {}
local sessions: { [Player]: Session } = {}
local targetLives: { [Model]: TargetLife } = {}
local nextTargetLife = 0
local notifyRemote: RemoteEvent? = nil
local maid = Maid.new()

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

local function isPlayer(value: any): boolean
	return typeof(value) == "Instance" and (value :: Instance):IsA("Player") and (value :: Instance).Parent == Players
end

local function isFinite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function notify(player: Player, kind: string, data: { [string]: any })
	local remote = notifyRemote
	if remote and player.Parent == Players then
		remote:FireClient(player, kind, data)
	end
end

local function newSession(): Session
	local counters = ProfileSchema.EmptyStats()
	counters.XP = 0
	return {
		Started = os.time(),
		Counters = counters,
		Ledger = AwardLedger.new(),
		PilotRecord = nil,
		PilotSince = os.clock(),
		ActiveSeconds = 0,
		ActiveInMinute = false,
		DistanceCarry = 0,
		LastMovedAt = nil,
		PushDue = nil,
		LastPushAt = 0,
		Closed = false,
	}
end

local function sessionOf(player: Player): Session?
	local s = sessions[player]
	if s and not s.Closed then
		return s
	end
	return nil
end

-- Schedules a profile push `delay` seconds from now (an earlier due time wins).
local function schedulePush(player: Player, delay: number)
	local s = sessionOf(player)
	if not s then
		return
	end
	local due = os.clock() + delay
	if s.PushDue == nil or due < (s.PushDue :: number) then
		s.PushDue = due
	end
end

-- The player responsible for a walker: its pilot, else its owner (if online).
local function crewOf(record: any): Player?
	if type(record) ~= "table" then
		return nil
	end
	if isPlayer(record.Pilot) then
		return record.Pilot
	end
	if isPlayer(record.Owner) then
		return record.Owner
	end
	return nil
end

local function playerFromShooter(shooter: any): Player?
	if isPlayer(shooter) then
		return shooter
	end
	-- Tolerate a walker record being passed as the shooter.
	if type(shooter) == "table" and isPlayer(shooter.Pilot) then
		return shooter.Pilot
	end
	return nil
end

local function refreshTally(player: Player)
	local customization = services.Customization
	if customization and type(customization.RefreshTally) == "function" then
		local ok, err = pcall(customization.RefreshTally, player)
		if not ok then
			warn("[Walker] Stats: tally refresh failed: " .. tostring(err))
		end
	end
end

------------------------------------------------------------------------------
-- Public API: statistics
------------------------------------------------------------------------------

-- Increments a lifetime statistic (and the session counter). Only known stat
-- names and positive finite amounts are accepted. Returns true when applied.
function Stats.Add(player: Player, stat: string, amount: number): boolean
	if not ProfileSchema.IsStat(stat) then
		warn("[Walker] Stats.Add: unknown statistic " .. tostring(stat))
		return false
	end
	if not isFinite(amount) or amount <= 0 or amount > MAX_AMOUNT_PER_ADD then
		return false
	end
	local s = sessionOf(player)
	local persistence = services.Persistence
	if not s or not persistence then
		return false
	end
	local applied = persistence.Update(player, function(profile: Profile)
		profile.Stats[stat] = math.min(ProfileSchema.MaxStatValue, (profile.Stats[stat] or 0) + amount)
	end)
	if not applied then
		return false
	end
	s.Counters[stat] = (s.Counters[stat] or 0) + amount
	if TALLY_STATS[stat] then
		refreshTally(player)
	end
	local continuous = stat == "Distance" or stat == "TimePiloted" or stat == "DamageReceived" or stat == "DamageDealt"
	schedulePush(player, if continuous then PUSH_CONTINUOUS_DELAY else 0)
	return true
end

-- Adds a recent-activity line (persisted, newest first, capped).
function Stats.Activity(player: Player, text: string)
	if type(text) ~= "string" or #text == 0 then
		return
	end
	local persistence = services.Persistence
	if not persistence then
		return
	end
	if persistence.Update(player, function(profile: Profile)
		ProfileSchema.PushActivity(profile, os.time(), text)
	end) then
		schedulePush(player, 0)
	end
end

-- Grants XP for a configured award kind. Refuses unknown kinds, invalid
-- multipliers, duplicate dedupe keys, cooldowns and impossible rates.
-- Returns (granted, reason?).
function Stats.Award(player: Player, kind: string, dedupeKey: string?, multiplier: number?): (boolean, string?)
	local amount, invalid = AwardLedger.Amount(kind, multiplier)
	if not amount then
		if invalid == "unknown award" then
			warn("[Walker] Stats.Award: unknown award kind " .. tostring(kind))
		end
		return false, invalid
	end
	local s = sessionOf(player)
	local persistence = services.Persistence
	if not s or not persistence then
		return false, "no session"
	end
	local profile: Profile? = persistence.GetProfile(player)
	if not profile then
		return false, "profile not loaded"
	end
	local ok, reason, persistentKey = s.Ledger:Claim(kind, dedupeKey, (profile :: Profile).Awarded)
	if not ok then
		if reason == "missing dedupe key" or reason == "invalid dedupe key" then
			warn(string.format("[Walker] Stats.Award(%s) refused: %s", kind, tostring(reason)))
		end
		return false, reason
	end

	local before, after = 1, 1
	local total = 0
	persistence.Update(player, function(p: Profile)
		total, before, after = AwardLedger.ApplyXP(p.XP, amount)
		p.XP = total
		if persistentKey then
			ProfileSchema.RecordAward(p, persistentKey, os.time())
		end
	end)
	s.Counters.XP = (s.Counters.XP or 0) + amount

	local progress = Experience.FromXP(total)
	notify(player, "XP", {
		Amount = amount,
		Reason = AwardLedger.Label(kind),
		Level = progress.Level,
		XP = total,
		IntoLevel = progress.IntoLevel,
		Next = progress.Needed,
	})
	if after > before then
		notify(player, "LevelUp", { Level = after })
		Stats.Activity(player, string.format("Promoted to pilot level %d", after))
	end
	schedulePush(player, if kind == "DistancePer100" or kind == "PilotMinute" or kind == "Hit" then PUSH_CONTINUOUS_DELAY else 0)
	return true, nil
end

------------------------------------------------------------------------------
-- Piloting time and distance
------------------------------------------------------------------------------

-- Adds the time since the last flush to TimePiloted and, while the engine was
-- online, towards the next PilotMinute award. `wasActive` overrides the engine
-- check (used on power changes, where record.Power already holds the new state).
local function flushPiloting(player: Player, wasActive: boolean?)
	local s = sessionOf(player)
	if not s or not s.PilotRecord then
		return
	end
	local now = os.clock()
	local elapsed = math.max(0, now - s.PilotSince)
	s.PilotSince = now
	if elapsed <= 0 then
		return
	end
	Stats.Add(player, "TimePiloted", elapsed)
	local record = s.PilotRecord
	local engineOnline = if wasActive ~= nil then wasActive else (record.Power == "OPERATIONAL")
	if engineOnline then
		s.ActiveSeconds += elapsed
		while s.ActiveSeconds >= PILOT_MINUTE do
			s.ActiveSeconds -= PILOT_MINUTE
			if s.ActiveInMinute then
				Stats.Award(player, "PilotMinute")
			end
			s.ActiveInMinute = false
		end
	end
end

local function startPiloting(player: Player, record: any)
	local s = sessionOf(player)
	if not s then
		return
	end
	if s.PilotRecord and s.PilotRecord ~= record then
		flushPiloting(player)
	end
	s.PilotRecord = record
	s.PilotSince = os.clock()
	s.LastMovedAt = nil
end

local function stopPiloting(player: Player, record: any?)
	local s = sessionOf(player)
	if not s or not s.PilotRecord then
		return
	end
	if record ~= nil and s.PilotRecord ~= record then
		return
	end
	flushPiloting(player)
	s.PilotRecord = nil
	s.LastMovedAt = nil
	schedulePush(player, 0)
end

local function markActive(player: Player?)
	if player then
		local s = sessionOf(player)
		if s then
			s.ActiveInMinute = true
		end
	end
end

local function onMoved(record: any, distance: any)
	if type(record) ~= "table" or not isPlayer(record.Pilot) then
		return
	end
	local player: Player = record.Pilot
	local s = sessionOf(player)
	if not s or not isFinite(distance) or distance <= 0 then
		return
	end
	-- Re-clamp against the time since the last report (anti-teleport).
	local now = os.clock()
	local window = if s.LastMovedAt then math.clamp(now - (s.LastMovedAt :: number), 0, 2) else 1
	s.LastMovedAt = now
	local cap = Config.Progression.MaxDistancePerSecond * window * DISTANCE_TOLERANCE
	local d = math.min(distance, cap)
	if d <= 0 then
		return
	end
	if not Stats.Add(player, "Distance", d) then
		return
	end
	if d >= ACTIVITY_DISTANCE then
		s.ActiveInMinute = true
	end
	s.DistanceCarry += d
	while s.DistanceCarry >= 100 do
		s.DistanceCarry -= 100
		Stats.Award(player, "DistancePer100")
	end
end

------------------------------------------------------------------------------
-- Event handlers
------------------------------------------------------------------------------

local function onBoarded(record: any, player: any)
	if isPlayer(player) then
		startPiloting(player, record)
	end
end

local function onUnboarded(record: any, player: any)
	if isPlayer(player) then
		stopPiloting(player, record)
	end
end

local function onPowerChanged(record: any, from: any, _to: any)
	if type(record) == "table" and isPlayer(record.Pilot) then
		-- Close the interval with the state it was spent in.
		flushPiloting(record.Pilot, from == "OPERATIONAL")
	end
end

local function onJumped(record: any)
	if type(record) == "table" and isPlayer(record.Pilot) then
		Stats.Add(record.Pilot, "Jumps", 1)
		markActive(record.Pilot)
	end
end

local function onEngineStarted(record: any)
	if type(record) == "table" and isPlayer(record.Pilot) then
		Stats.Add(record.Pilot, "EngineStarts", 1)
	end
end

local function onComponentDamaged(record: any, _component: any, amount: any, _source: any)
	local victim = crewOf(record)
	if victim and isFinite(amount) and amount > 0 then
		Stats.Add(victim, "DamageReceived", math.min(amount, MAX_DAMAGE_PER_EVENT))
	end
end

local function onDestroyed(record: any, cause: any, source: any)
	if type(record) ~= "table" then
		return
	end
	local victim = crewOf(record)
	if victim then
		Stats.Add(victim, "TimesDestroyed", 1)
		Stats.Activity(victim, string.format("Walker %s destroyed (%s)", tostring(record.Serial or "?"), string.upper(tostring(cause or "unknown"))))
		-- The pilot no longer flies a destroyed walker.
		stopPiloting(victim, record)
	end
	local attacker: Player? = nil
	if type(source) == "table" and isPlayer(source.Player) then
		attacker = source.Player
	end
	if not attacker then
		return
	end
	local attackerPlayer = attacker :: Player
	if attackerPlayer.UserId == record.OwnerUserId or attackerPlayer == victim then
		return -- own walker: no credit
	end
	Stats.Add(attackerPlayer, "WalkersDestroyed", 1)
	-- Each walker deployment (unique WalkerId) pays once.
	if type(record.Id) == "string" then
		local granted = Stats.Award(attackerPlayer, "WalkerDestroyed", "walker:" .. record.Id)
		if granted then
			local pilotName = if victim then victim.Name else "unmanned"
			Stats.Activity(attackerPlayer, string.format("Destroyed walker %s (%s)", tostring(record.Serial or "?"), pilotName))
		end
	end
end

local function onFired(_record: any, shooter: any)
	local player = playerFromShooter(shooter)
	if player then
		Stats.Add(player, "ShotsFired", 1)
		markActive(player)
	end
end

local function onHit(record: any, targetModel: any, shooter: any, damage: any, _component: any)
	local player = playerFromShooter(shooter)
	if not player then
		return
	end
	if record == nil and targetModel == nil then
		return -- world hit: not a hit
	end
	if type(record) == "table" and (record.OwnerUserId == player.UserId or record.Pilot == player) then
		return -- hitting your own walker earns nothing
	end
	Stats.Add(player, "Hits", 1)
	if isFinite(damage) and damage > 0 then
		Stats.Add(player, "DamageDealt", math.min(damage, MAX_DAMAGE_PER_EVENT))
	end
	Stats.Award(player, "Hit")
end

-- A target "life" lasts until its TargetHealth attribute is restored above 0
-- (respawn) or the model is removed. Each life pays out once, to one shooter,
-- even if TargetDestroyed fired twice for it.
local function claimTargetLife(model: Model): number?
	local life = targetLives[model]
	if life then
		if life.Claimed then
			return nil
		end
	else
		nextTargetLife += 1
		local lifeMaid = Maid.new()
		local newLife: TargetLife = { Id = nextTargetLife, Claimed = false, Maid = lifeMaid }
		life = newLife
		targetLives[model] = newLife
		local function endLife()
			if targetLives[model] == newLife then
				targetLives[model] = nil
			end
			lifeMaid:Destroy()
		end
		lifeMaid:Add(model:GetAttributeChangedSignal(Attributes.TargetHealth):Connect(function()
			local health = model:GetAttribute(Attributes.TargetHealth)
			if type(health) == "number" and health > 0 then
				endLife() -- respawned: the next destruction is a new life
			end
		end))
		lifeMaid:Add(model.AncestryChanged:Connect(function()
			if not model:IsDescendantOf(game) then
				endLife()
			end
		end))
	end
	local current = life :: TargetLife
	current.Claimed = true
	return current.Id
end

local function onTargetDestroyed(targetModel: any, shooter: any)
	local player = playerFromShooter(shooter)
	if not player or typeof(targetModel) ~= "Instance" or not (targetModel :: Instance):IsA("Model") then
		return
	end
	local model = targetModel :: Model
	local lifeId = claimTargetLife(model)
	if not lifeId then
		return -- this life was already credited
	end
	Stats.Add(player, "TargetsDestroyed", 1)
	local name = model:GetAttribute(Attributes.TargetName)
	local granted = Stats.Award(player, "TargetDestroyed", "target-life:" .. tostring(lifeId))
	if granted then
		Stats.Activity(player, string.format("Destroyed %s", if type(name) == "string" and #name > 0 then name else "target"))
	end
end

------------------------------------------------------------------------------
-- Profile snapshot
------------------------------------------------------------------------------

-- The data shape of Notify "Profile" (see src/client/ProfileStore.luau). Works
-- before the profile is loaded (defaults, Persistence = "Loading").
function Stats.ProfileData(player: Player): { [string]: any }
	local persistence = services.Persistence
	local profile: Profile? = if persistence then persistence.GetProfile(player) else nil
	local source: Profile = profile or ProfileSchema.Defaults(player.UserId)
	local progress = Experience.FromXP(source.XP)
	local s = sessions[player]

	local lessons: { any } = {}
	local mission = services.Mission
	if mission and type(mission.Lessons) == "function" then
		local ok, result = pcall(mission.Lessons, player)
		if ok and type(result) == "table" then
			lessons = result
		elseif not ok then
			warn("[Walker] Stats: Mission.Lessons failed: " .. tostring(result))
		end
	end

	local customization: any = nil
	local customizationService = services.Customization
	if customizationService and type(customizationService.Get) == "function" then
		local ok, result = pcall(customizationService.Get, player)
		if ok then
			customization = result
		end
	end

	local isAdmin = false
	local admin = services.Admin
	if admin and type(admin.IsAdmin) == "function" then
		local ok, result = pcall(admin.IsAdmin, player)
		isAdmin = ok and result == true
	end

	local session: { [string]: number } = if s then ProfileSchema.Clone(s.Counters) else ProfileSchema.EmptyStats()
	session.Started = if s then s.Started else os.time()

	return {
		Stats = ProfileSchema.Clone(source.Stats),
		Session = session,
		Level = progress.Level,
		XP = source.XP,
		IntoLevel = progress.IntoLevel,
		Next = progress.Needed,
		Lessons = lessons,
		Recent = ProfileSchema.Clone(source.Recent),
		History = ProfileSchema.Clone(source.History),
		Customization = customization,
		Settings = ProfileSchema.Clone(source.Settings),
		Persistence = if persistence then persistence.Status(player) else "Offline",
		IsAdmin = isAdmin,
		Serial = source.Serial,
	}
end

-- Pushes Notify "Profile" to the pilot, debounced to one push per second.
function Stats.SendProfile(player: Player)
	schedulePush(player, 0)
end

local function pushLoop()
	while true do
		task.wait(0.25)
		local now = os.clock()
		local due: { Player } = {}
		for player, s in sessions do
			local at = s.PushDue
			if not s.Closed and at ~= nil and now >= at and now - s.LastPushAt >= PUSH_MIN_INTERVAL then
				s.PushDue = nil
				s.LastPushAt = now
				table.insert(due, player)
			end
		end
		-- Build snapshots outside the sessions traversal (callbacks into other
		-- services must not be able to break the iteration).
		for _, player in due do
			if not sessionOf(player) then
				continue
			end
			local ok, data = pcall(Stats.ProfileData, player)
			if ok then
				notify(player, "Profile", data)
			else
				warn("[Walker] Stats: profile snapshot failed: " .. tostring(data))
			end
		end
	end
end

local function pilotLoop()
	while true do
		task.wait(PILOT_FLUSH_INTERVAL)
		local piloting: { Player } = {}
		for player, s in sessions do
			if not s.Closed and s.PilotRecord then
				table.insert(piloting, player)
			end
		end
		for _, player in piloting do
			local s = sessionOf(player)
			if not s or not s.PilotRecord then
				continue
			end
			local ok, err = pcall(function()
				if (s :: Session).PilotRecord.Pilot ~= player then
					-- Missed an Unboarded event (e.g. a service error): stop counting.
					stopPiloting(player)
				else
					flushPiloting(player)
				end
			end)
			if not ok then
				warn("[Walker] Stats: piloting flush failed: " .. tostring(err))
			end
		end
	end
end

------------------------------------------------------------------------------
-- Session lifecycle
------------------------------------------------------------------------------

-- Persistence.Releasing: last chance to write this session before the final save.
local function onReleasing(player: Player, _profile: Profile)
	local s = sessions[player]
	if not s or s.Closed then
		return
	end
	stopPiloting(player)
	local c = s.Counters
	local hadActivity = (c.XP or 0) > 0 or (c.TimePiloted or 0) > 0 or (c.Distance or 0) > 0 or (c.Deployments or 0) > 0
	if hadActivity then
		local persistence = services.Persistence
		persistence.Update(player, function(profile: Profile)
			ProfileSchema.PushHistory(profile, {
				Start = s.Started,
				End = os.time(),
				Distance = math.floor((c.Distance or 0) * 10 + 0.5) / 10,
				TimePiloted = math.floor(c.TimePiloted or 0),
				Hits = c.Hits or 0,
				XP = c.XP or 0,
			})
		end)
	end
	s.Closed = true
	sessions[player] = nil
end

local function connectEvents(events: any, handlers: { [string]: (...any) -> () }, owner: string)
	if type(events) ~= "table" then
		warn("[Walker] Stats: " .. owner .. ".Events unavailable; its statistics will not be counted")
		return
	end
	for name, handler in handlers do
		local signal = events[name]
		if type(signal) == "table" and type(signal.Connect) == "function" then
			maid:Add(signal:Connect(handler))
		else
			warn(string.format("[Walker] Stats: %s.Events.%s missing", owner, name))
		end
	end
end

function Stats.Init(registry: { [string]: any })
	services = registry
end

function Stats.Start()
	notifyRemote = Remotes.GetEvent(Remotes.Notify)

	local function track(player: Player)
		if not sessions[player] then
			sessions[player] = newSession()
		end
	end
	maid:Add(Players.PlayerAdded:Connect(track))
	for _, player in Players:GetPlayers() do
		track(player)
	end
	maid:Add(Players.PlayerRemoving:Connect(function(player)
		-- Deferred so Persistence's synchronous Releasing (history) runs first;
		-- this only cleans up sessions whose profile never loaded.
		task.defer(function()
			local s = sessions[player]
			if s then
				s.Closed = true
				sessions[player] = nil
			end
		end)
	end))

	local persistence = services.Persistence
	if persistence then
		maid:Add(persistence.ProfileLoaded:Connect(function(player: Player)
			track(player)
			schedulePush(player, 0)
		end))
		maid:Add(persistence.Releasing:Connect(onReleasing))
	end

	local vehicle = services.VehicleController
	connectEvents(if vehicle then vehicle.Events else nil, {
		Boarded = onBoarded,
		Unboarded = onUnboarded,
		PowerChanged = onPowerChanged,
		Moved = onMoved,
		Jumped = onJumped,
		EngineStarted = onEngineStarted,
		ComponentDamaged = onComponentDamaged,
		Destroyed = onDestroyed,
	}, "VehicleController")

	local combat = services.Combat
	connectEvents(if combat then combat.Events else nil, {
		Fired = onFired,
		Hit = onHit,
		TargetDestroyed = onTargetDestroyed,
	}, "Combat")

	local registry = services.WalkerRegistry
	if registry and registry.Removed then
		maid:Add(registry.Removed:Connect(function(record: any)
			for player, s in sessions do
				if s.PilotRecord == record then
					stopPiloting(player, record)
				end
			end
		end))
	end

	task.spawn(pushLoop)
	task.spawn(pilotLoop)
end

return Stats
