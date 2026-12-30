--!strict
-- Pilot profile schema: defaults, validation / reconciliation of stored data,
-- step-wise migrations between schema versions, the DataStore document
-- wrapper (profile + session lock) and the per-pilot serial number.
--
-- Pure module: no services, no yielding, no clock reads. Persistence uses it
-- for every load and save; tests/persistence.spec.luau covers it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Customization = require(Shared.Sim.Customization)
local SettingsSchema = require(Shared.Sim.SettingsSchema)

local ProfileSchema = {}

-- Current schema version. Bump it and add a MIGRATIONS step whenever the
-- stored shape changes.
ProfileSchema.Version = 1

-- Every lifetime statistic a profile carries (all non-negative numbers).
-- DamageDealt / DamageReceived are tracked because SPEC section 11 asks for them.
ProfileSchema.StatNames = {
	"TimePiloted", -- seconds in the pilot seat
	"Distance", -- studs travelled while piloting
	"Deployments",
	"ShotsFired",
	"Hits",
	"TargetsDestroyed",
	"WalkersDestroyed",
	"TimesDestroyed",
	"Jumps",
	"Repairs",
	"LessonsCompleted",
	"EngineStarts",
	"DamageDealt",
	"DamageReceived",
}

-- Sanity ceilings for stored values (anything above is treated as corrupt).
ProfileSchema.MaxStatValue = 1e12
ProfileSchema.MaxActivityText = 96
ProfileSchema.MaxAwardKeyLength = 96
ProfileSchema.MaxAwardedKeys = 256

export type ActivityEntry = { Time: number, Text: string }
export type HistoryEntry = {
	Start: number,
	End: number,
	Distance: number,
	TimePiloted: number,
	Hits: number,
	XP: number,
}

export type Profile = {
	Version: number,
	Stats: { [string]: number },
	XP: number,
	Lessons: { [string]: boolean },
	Recent: { ActivityEntry }, -- newest first
	History: { HistoryEntry }, -- oldest first
	Customization: string, -- Customization.Encode
	Settings: { [string]: any }, -- SettingsSchema
	Serial: string,
	-- Persistent award dedupe keys ("Kind:key" -> unix time of the award), e.g.
	-- one-time lesson completion XP. Survives sessions so it can never repeat.
	Awarded: { [string]: number },
}

export type Lock = { JobId: string, Time: number }

export type ReconcileInfo = {
	New: boolean, -- no stored data existed
	FromVersion: number,
	Migrated: boolean,
	Newer: boolean, -- written by a newer schema: treat as read-only
	Repaired: { string }, -- fields that held invalid data and were reset
}

local HISTORY_FIELDS = { "Start", "End", "Distance", "TimePiloted", "Hits", "XP" }

------------------------------------------------------------------------------
-- Small validators
------------------------------------------------------------------------------

local function isFinite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Finite, non-negative, below the sanity ceiling.
local function nonNegative(v: any): number?
	if isFinite(v) and v >= 0 and v <= ProfileSchema.MaxStatValue then
		return v
	end
	return nil
end

local function cleanText(v: any, maxLength: number): string?
	if type(v) ~= "string" or #v == 0 then
		return nil
	end
	if not utf8.len(v) then
		return nil
	end
	if #v <= maxLength then
		return v
	end
	-- Truncate on a UTF-8 boundary.
	local cut = utf8.offset(v, maxLength + 1)
	local truncated = string.sub(v, 1, (cut or (maxLength + 1)) - 1)
	while #truncated > maxLength do
		truncated = string.sub(truncated, 1, #truncated - 1)
	end
	if not utf8.len(truncated) then
		return nil
	end
	return truncated
end

local function knownLessons(): { [string]: boolean }
	local out = {}
	for _, lesson in Config.Training.Lessons do
		out[lesson.Id] = true
	end
	return out
end

------------------------------------------------------------------------------
-- Serial numbers
------------------------------------------------------------------------------

local SERIAL_LETTERS = "ABCDEFGHJKLMNPRSTUVWXYZ" -- no I, O, Q (read as digits)
local MODULUS = 2147483647 -- 2^31 - 1 (MINSTD); products stay below 2^53

local function escapePattern(text: string): string
	return (string.gsub(text, "%p", "%%%0"))
end

-- Deterministic serial for a pilot: "<prefix>-" followed by two letters and
-- four digits, e.g. "WR-KT4821". Derived only from the UserId, so it is
-- stable across servers, sessions and offline play. It is a display serial,
-- not a unique key (5.29 million combinations).
function ProfileSchema.SerialFor(userId: number): string
	local id = math.abs(math.floor(if isFinite(userId) then userId else 0))
	local h = (id % MODULUS + math.floor(id / MODULUS) * 7919) % MODULUS
	if h == 0 then
		h = 1
	end
	for _ = 1, 4 do
		h = (h * 48271) % MODULUS
	end
	local a = h % #SERIAL_LETTERS
	h = math.floor(h / #SERIAL_LETTERS)
	local b = h % #SERIAL_LETTERS
	h = math.floor(h / #SERIAL_LETTERS)
	local digits = h % 10000
	return string.format(
		"%s-%s%s%04d",
		Config.Identity.SerialPrefix,
		string.sub(SERIAL_LETTERS, a + 1, a + 1),
		string.sub(SERIAL_LETTERS, b + 1, b + 1),
		digits
	)
end

function ProfileSchema.IsSerial(value: any): boolean
	if type(value) ~= "string" then
		return false
	end
	local pattern = "^" .. escapePattern(Config.Identity.SerialPrefix) .. "%-%u%u%d%d%d%d$"
	return string.find(value, pattern) ~= nil
end

-- The numeric part of a serial, used as the painted unit number.
function ProfileSchema.UnitNumber(serial: string): string
	local digits = string.gsub(serial, "%D", "")
	if #digits == 0 then
		return "0"
	end
	return digits
end

------------------------------------------------------------------------------
-- Defaults
------------------------------------------------------------------------------

function ProfileSchema.EmptyStats(): { [string]: number }
	local stats = {}
	for _, name in ProfileSchema.StatNames do
		stats[name] = 0
	end
	return stats
end

function ProfileSchema.IsStat(name: any): boolean
	return type(name) == "string" and table.find(ProfileSchema.StatNames, name) ~= nil
end

function ProfileSchema.Defaults(userId: number): Profile
	return {
		Version = ProfileSchema.Version,
		Stats = ProfileSchema.EmptyStats(),
		XP = 0,
		Lessons = {},
		Recent = {},
		History = {},
		Customization = Customization.Encode(Customization.Default()),
		Settings = SettingsSchema.Defaults(),
		Serial = ProfileSchema.SerialFor(userId),
		Awarded = {},
	}
end

------------------------------------------------------------------------------
-- Migrations
------------------------------------------------------------------------------

-- MIGRATIONS[v] upgrades raw data from version v to v + 1, in place, on a
-- shallow copy owned by Reconcile. Validation happens afterwards, so a step
-- only has to translate shapes, not sanitise values.
local MIGRATIONS: { [number]: ({ [any]: any }) -> () } = {
	-- 0 -> 1: unversioned documents (hand-edited in a DataStore editor or written
	-- by external tooling) may list completed lessons as an array of ids and
	-- store customization as a selection table.
	[0] = function(data)
		local lessons = data.Lessons
		if type(lessons) == "table" and #lessons > 0 then
			local map: { [string]: boolean } = {}
			for _, id in ipairs(lessons) do
				if type(id) == "string" then
					map[id] = true
				end
			end
			data.Lessons = map
		end
		if type(data.Customization) == "table" then
			local selection = Customization.Validate(data.Customization)
			data.Customization = if selection then Customization.Encode(selection) else nil
		end
	end,
}

------------------------------------------------------------------------------
-- Reconcile
------------------------------------------------------------------------------

-- Turns untrusted stored data into a complete, valid profile. Unknown keys are
-- dropped, invalid values are reset (and listed in info.Repaired), arrays are
-- capped. Never errors.
function ProfileSchema.Reconcile(raw: any, userId: number): (Profile, ReconcileInfo)
	local info: ReconcileInfo = {
		New = false,
		FromVersion = ProfileSchema.Version,
		Migrated = false,
		Newer = false,
		Repaired = {},
	}
	local out = ProfileSchema.Defaults(userId)
	if type(raw) ~= "table" then
		info.New = true
		return out, info
	end

	local data: { [any]: any } = table.clone(raw)
	local version = data.Version
	if not (isFinite(version) and version >= 0 and version % 1 == 0) then
		version = 0
	end
	info.FromVersion = version
	if version > ProfileSchema.Version then
		-- Written by a newer build. Read it as well as we can, but the caller
		-- must not save it back (that would drop fields this build does not know).
		info.Newer = true
	else
		while version < ProfileSchema.Version do
			local step = MIGRATIONS[version]
			if step then
				step(data)
			end
			version += 1
			info.Migrated = true
		end
	end

	local function repaired(field: string)
		table.insert(info.Repaired, field)
	end

	-- Stats
	if type(data.Stats) == "table" then
		for _, name in ProfileSchema.StatNames do
			local value = data.Stats[name]
			if value ~= nil then
				local clean = nonNegative(value)
				if clean then
					out.Stats[name] = clean
				else
					repaired("Stats." .. name)
				end
			end
		end
	elseif data.Stats ~= nil then
		repaired("Stats")
	end

	-- XP (whole numbers)
	if data.XP ~= nil then
		local xp = nonNegative(data.XP)
		if xp then
			out.XP = math.floor(xp)
		else
			repaired("XP")
		end
	end

	-- Lessons: only ids the game knows, only `true`.
	if type(data.Lessons) == "table" then
		local known = knownLessons()
		for id, done in data.Lessons do
			if type(id) == "string" and known[id] and done == true then
				out.Lessons[id] = true
			end
		end
	elseif data.Lessons ~= nil then
		repaired("Lessons")
	end

	-- Recent activity (newest first, capped).
	if type(data.Recent) == "table" then
		local limit = Config.Progression.RecentActivityLimit
		for _, item in ipairs(data.Recent) do
			if #out.Recent >= limit then
				break
			end
			local entry: any = item
			if type(entry) == "table" then
				local time = nonNegative(entry.Time)
				local text = cleanText(entry.Text, ProfileSchema.MaxActivityText)
				if time and text then
					table.insert(out.Recent, { Time = time, Text = text })
				end
			end
		end
	elseif data.Recent ~= nil then
		repaired("Recent")
	end

	-- History (oldest first, keep the newest HistoryLimit entries).
	if type(data.History) == "table" then
		local valid: { HistoryEntry } = {}
		for _, item in ipairs(data.History) do
			local entry: any = item
			if type(entry) == "table" then
				local clean: { [string]: number } = {}
				local ok = true
				for _, field in HISTORY_FIELDS do
					local value = nonNegative(entry[field])
					if value == nil then
						ok = false
						break
					end
					clean[field] = value
				end
				if ok then
					table.insert(valid, (clean :: any) :: HistoryEntry)
				end
			end
		end
		local limit = Config.Progression.HistoryLimit
		local first = math.max(1, #valid - limit + 1)
		for i = first, #valid do
			table.insert(out.History, valid[i])
		end
	elseif data.History ~= nil then
		repaired("History")
	end

	-- Customization (normalised through decode/encode).
	if data.Customization ~= nil then
		local selection = Customization.Decode(data.Customization)
		if selection then
			out.Customization = Customization.Encode(selection)
		else
			repaired("Customization")
		end
	end

	-- Settings (presentation only; sanitised against the schema).
	if type(data.Settings) == "table" then
		out.Settings = SettingsSchema.Sanitize(data.Settings, nil)
	elseif data.Settings ~= nil then
		repaired("Settings")
	end

	-- Serial: keep a valid stored one (stability), otherwise the derived one.
	if ProfileSchema.IsSerial(data.Serial) then
		out.Serial = data.Serial
	elseif data.Serial ~= nil then
		repaired("Serial")
	end

	-- Persistent award keys.
	if type(data.Awarded) == "table" then
		local keys: { { Key: string, Time: number } } = {}
		for key, time in data.Awarded do
			local t = nonNegative(time)
			if type(key) == "string" and #key > 0 and #key <= ProfileSchema.MaxAwardKeyLength and t then
				table.insert(keys, { Key = key, Time = t })
			end
		end
		if #keys > ProfileSchema.MaxAwardedKeys then
			table.sort(keys, function(a: { Key: string, Time: number }, b: { Key: string, Time: number }): boolean
				return a.Time > b.Time
			end)
			repaired("Awarded")
		end
		for i = 1, math.min(#keys, ProfileSchema.MaxAwardedKeys) do
			out.Awarded[keys[i].Key] = keys[i].Time
		end
	elseif data.Awarded ~= nil then
		repaired("Awarded")
	end

	return out, info
end

------------------------------------------------------------------------------
-- Profile helpers used by services
------------------------------------------------------------------------------

-- Inserts a recent-activity line (newest first) and trims the list.
function ProfileSchema.PushActivity(profile: Profile, time: number, text: string)
	local clean = cleanText(text, ProfileSchema.MaxActivityText)
	if not clean then
		return
	end
	table.insert(profile.Recent, 1, { Time = time, Text = clean })
	local limit = Config.Progression.RecentActivityLimit
	while #profile.Recent > limit do
		table.remove(profile.Recent)
	end
end

-- Appends a session summary (oldest first) and trims the list.
function ProfileSchema.PushHistory(profile: Profile, entry: HistoryEntry)
	table.insert(profile.History, entry)
	local limit = Config.Progression.HistoryLimit
	while #profile.History > limit do
		table.remove(profile.History, 1)
	end
end

-- Records a persistent award key, evicting the oldest keys beyond the cap.
function ProfileSchema.RecordAward(profile: Profile, key: string, time: number)
	profile.Awarded[key] = time
	local count = 0
	local oldestKey: string? = nil
	local oldestTime = math.huge
	for k, t in profile.Awarded do
		count += 1
		if t < oldestTime then
			oldestTime = t
			oldestKey = k
		end
	end
	if count > ProfileSchema.MaxAwardedKeys and oldestKey and oldestKey ~= key then
		profile.Awarded[oldestKey] = nil
	end
end

-- Deep copy of plain data (used for snapshots sent to clients).
function ProfileSchema.Clone(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local out = {}
	for k, v in value do
		out[k] = ProfileSchema.Clone(v)
	end
	return out
end

------------------------------------------------------------------------------
-- DataStore document: { Profile = <profile>, SessionLock = { JobId, Time }? }
------------------------------------------------------------------------------

local function readLock(value: any): Lock?
	if type(value) == "table" and type(value.JobId) == "string" and isFinite(value.Time) then
		return { JobId = value.JobId, Time = value.Time }
	end
	return nil
end

function ProfileSchema.Pack(profile: Profile, lock: Lock?): { [string]: any }
	return {
		Profile = profile,
		SessionLock = if lock then { JobId = lock.JobId, Time = lock.Time } else nil,
	}
end

-- Splits a stored document into (raw profile data, session lock). Accepts the
-- wrapped format and a bare (unwrapped) profile table.
function ProfileSchema.Unpack(document: any): (any, Lock?)
	if type(document) ~= "table" then
		return nil, nil
	end
	if type(document.Profile) == "table" then
		return document.Profile, readLock(document.SessionLock)
	end
	if document.Stats ~= nil or document.XP ~= nil or document.Version ~= nil then
		return document, readLock(document.SessionLock)
	end
	return nil, readLock(document.SessionLock)
end

return ProfileSchema
