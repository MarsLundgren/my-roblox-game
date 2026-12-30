--!strict
-- Pilot profiles in a DataStore (ARCHITECTURE section 7).
--
--   * One document per pilot: key Config.Persistence.KeyPrefix .. UserId in
--     Config.Persistence.StoreName, shaped { Profile = <profile>, SessionLock = { JobId, Time } }.
--   * Every read/write is an UpdateAsync wrapped in pcall, preceded by a
--     request-budget check and retried with exponential backoff.
--   * Session lock: a server only writes a profile while the stored lock names
--     its JobId. Loading waits up to LoadWaitForLock seconds for another
--     server's live lock, then takes it over; locks older than
--     SessionLockTimeout are stale and taken immediately. A server whose lock
--     was taken stops saving and kicks the pilot (they joined elsewhere).
--   * Autosave every AutosaveInterval seconds (dirty profiles, plus a lock
--     refresh), save + release on PlayerRemoving, and BindToClose saves every
--     remaining pilot within ~25 s.
--   * Offline fallback: when DataStores are unavailable (unpublished place,
--     Studio without API access) profiles live in memory only, Status() says
--     "Offline" and one clear warning is printed. A pilot whose load failed for
--     a transient reason is also kept offline and is NEVER saved, so a default
--     profile can never overwrite real data.

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Signal = require(Shared.Util.Signal)
local ProfileSchema = require(script.Parent.Data.ProfileSchema)
local StorePolicy = require(script.Parent.Data.StorePolicy)

type Profile = ProfileSchema.Profile
type Lock = ProfileSchema.Lock

export type Status = "Online" | "Offline" | "Loading"

type Entry = {
	Player: Player,
	Key: string,
	Data: Profile,
	Status: Status,
	CanSave: boolean, -- false for offline/read-only profiles
	Dirty: boolean,
	Saving: boolean,
	LastWriteAt: number, -- os.clock() of the last write attempt
	LockRefreshedAt: number, -- os.time() of the last lock write
	Closing: boolean, -- final save started (Releasing fired)
	Released: boolean, -- no further updates are accepted
}

local Persistence = {}

-- (player: Player, profile: Profile) once a profile is available (online or offline).
Persistence.ProfileLoaded = Signal.new()
-- (player: Player, profile: Profile) fired synchronously just before a pilot's
-- final save (leaving or server shutdown). Last chance to write session data.
Persistence.Releasing = Signal.new()

local P = Config.Persistence
local SHUTDOWN_BUDGET = 25 -- seconds BindToClose may spend saving
local BUDGET_WAIT = 10 -- longest wait for DataStore request budget (normal operation)
local LOCK_RETRY_INTERVAL = 2.5 -- seconds between attempts while another server holds the lock
local AUTOSAVE_STAGGER = 0.25 -- seconds between individual autosaves

local store: DataStore? = nil
local storeAvailable = true
local offlineReason: string? = nil
local offlineWarned = false
local jobId = ""
local closing = false
local shutdownDeadline = math.huge -- os.clock() time by which BindToClose must finish
local activeOps = 0 -- loads and final saves in flight (BindToClose waits for these)

local entries: { [Player]: Entry } = {}
local loading: { [Player]: boolean } = {}
local leftWhileLoading: { [Player]: boolean } = {}

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

local function keyFor(userId: number): string
	return P.KeyPrefix .. tostring(userId)
end

local function goOffline(reason: string)
	storeAvailable = false
	offlineReason = reason
	if not offlineWarned then
		offlineWarned = true
		warn(
			"[Walker] Persistence OFFLINE: "
				.. reason
				.. ". Pilot profiles are kept in memory for this server only and will NOT be saved. "
				.. "Publish the place and enable Game Settings > Security > 'Enable Studio Access to API Services' to save progress."
		)
	end
end

-- Waits (bounded by `deadline`, an os.clock() time) until the request budget
-- allows one more call of `requestType`. Returns false if the deadline passes.
local function waitForBudget(requestType: Enum.DataStoreRequestType, deadline: number): boolean
	while true do
		local ok, budget = pcall(function()
			return DataStoreService:GetRequestBudgetForRequestType(requestType)
		end)
		if not ok or budget >= 1 then
			-- If the budget query itself fails, let the request try and report.
			return true
		end
		if os.clock() >= deadline then
			return false
		end
		task.wait(0.5)
	end
end

-- Runs a DataStore call with budget checks, retries and backoff.
-- Returns (true, ...results) or (false, errorMessage).
local function withRetries(label: string, requestType: Enum.DataStoreRequestType, deadline: number, call: () -> ()): (boolean, string?)
	local lastError = "unknown error"
	if closing then
		-- Never plan past the shutdown window, whoever started the request.
		deadline = math.min(deadline, shutdownDeadline)
	end
	for attempt = 1, P.MaxRetries do
		if not storeAvailable then
			return false, offlineReason or "DataStores unavailable"
		end
		if not waitForBudget(requestType, deadline) then
			return false, "request budget exhausted"
		end
		local ok, err = pcall(call)
		if ok then
			return true, nil
		end
		lastError = tostring(err)
		local kind = StorePolicy.ClassifyError(lastError)
		if kind == "Unavailable" then
			goOffline("DataStore access refused (" .. lastError .. ")")
			return false, lastError
		elseif kind == "Invalid" then
			warn(string.format("[Walker] Persistence %s rejected: %s", label, lastError))
			return false, lastError
		end
		if attempt < P.MaxRetries then
			local delay = StorePolicy.BackoffDelay(attempt, P.RetryBaseDelay)
			if os.clock() + delay > deadline then
				break
			end
			warn(string.format("[Walker] Persistence %s failed (attempt %d/%d): %s; retrying in %.1f s", label, attempt, P.MaxRetries, lastError, delay))
			task.wait(delay)
		end
	end
	warn(string.format("[Walker] Persistence %s gave up: %s", label, lastError))
	return false, lastError
end

local function makeEntry(player: Player, data: Profile, status: Status, canSave: boolean): Entry
	return {
		Player = player,
		Key = keyFor(player.UserId),
		Data = data,
		Status = status,
		CanSave = canSave,
		Dirty = false,
		Saving = false,
		LastWriteAt = os.clock(),
		LockRefreshedAt = os.time(),
		Closing = false,
		Released = false,
	}
end

------------------------------------------------------------------------------
-- Saving
------------------------------------------------------------------------------

-- Writes the entry's profile. `release` clears the session lock.
-- Returns true when the data is safely stored.
local function save(entry: Entry, release: boolean, deadline: number): boolean
	if not entry.CanSave or not storeAvailable or not store then
		return false
	end
	-- One write per entry at a time, and respect the per-key write rate.
	while entry.Saving do
		if os.clock() >= deadline then
			return false
		end
		task.wait(0.1)
	end
	if not entry.CanSave then
		return false
	end
	entry.Saving = true
	local gap = StorePolicy.MinWriteGap - (os.clock() - entry.LastWriteAt)
	if gap > 0 then
		task.wait(math.min(gap, math.max(0, deadline - os.clock())))
	end

	local lockLost = false
	entry.Dirty = false
	local dataStore = store :: DataStore
	local ok = withRetries("save " .. entry.Key, Enum.DataStoreRequestType.UpdateAsync, deadline, function()
		lockLost = false
		dataStore:UpdateAsync(entry.Key, function(old: any)
			local _, lock = ProfileSchema.Unpack(old)
			if not StorePolicy.CanSave(old ~= nil, lock, jobId) then
				lockLost = true
				return nil -- cancel: another server owns this profile now
			end
			local newLock: Lock? = if release then nil else { JobId = jobId, Time = os.time() }
			return ProfileSchema.Pack(entry.Data, newLock)
		end)
	end)
	entry.LastWriteAt = os.clock()
	entry.Saving = false

	if ok and lockLost then
		entry.CanSave = false
		entry.Status = "Offline"
		warn(string.format("[Walker] Profile %s is locked by another server; this server stopped saving it.", entry.Key))
		local player = entry.Player
		if not release and player.Parent == Players then
			player:Kick("Your pilot profile was opened on another server. Please rejoin.")
		end
		return false
	end
	if ok then
		if not release then
			entry.LockRefreshedAt = os.time()
		end
		return true
	end
	-- Failed: keep it dirty so the next autosave tries again.
	entry.Dirty = true
	return false
end

-- Fires Releasing, writes the final save and drops the cache entry. Idempotent.
local function release(player: Player, deadline: number)
	local entry = entries[player]
	if not entry or entry.Closing then
		return
	end
	entry.Closing = true
	activeOps += 1
	-- Synchronous: listeners (Stats) append session data with Update() before
	-- the profile is frozen and written.
	Persistence.Releasing:Fire(player, entry.Data)
	entry.Released = true
	local ok, err = pcall(save, entry, true, deadline)
	if not ok then
		warn("[Walker] Persistence final save error for " .. entry.Key .. ": " .. tostring(err))
	end
	if entries[player] == entry then
		entries[player] = nil
	end
	activeOps -= 1
end

------------------------------------------------------------------------------
-- Loading
------------------------------------------------------------------------------

local function finishLoad(player: Player, entry: Entry)
	loading[player] = nil
	if leftWhileLoading[player] or player.Parent ~= Players then
		-- The pilot left while we were loading: release the lock straight away.
		leftWhileLoading[player] = nil
		entries[player] = entry
		release(player, os.clock() + SHUTDOWN_BUDGET)
		return
	end
	entries[player] = entry
	Persistence.ProfileLoaded:Fire(player, entry.Data)
end

local function loadOffline(player: Player, reason: string?)
	local profile = ProfileSchema.Defaults(player.UserId)
	if reason and player.Parent == Players then
		warn(string.format("[Walker] Profile for %s could not be loaded (%s); playing with an unsaved profile.", player.Name, reason))
	end
	finishLoad(player, makeEntry(player, profile, "Offline", false))
end

local function load(player: Player)
	if loading[player] or entries[player] then
		return
	end
	loading[player] = true
	activeOps += 1

	if not storeAvailable or not store then
		loadOffline(player, nil)
		activeOps -= 1
		return
	end

	local key = keyFor(player.UserId)
	local dataStore = store :: DataStore
	local started = os.clock()
	local deadline = started + P.LoadWaitForLock + P.MaxRetries * StorePolicy.MaxBackoff
	local result: Profile? = nil
	local readOnly = false
	local failure: string? = nil

	while true do
		local waited = os.clock() - started
		local decision: StorePolicy.LockDecision = "Acquire"
		local loaded: Profile? = nil
		local info: ProfileSchema.ReconcileInfo? = nil
		local ok, err = withRetries("load " .. key, Enum.DataStoreRequestType.UpdateAsync, deadline, function()
			decision = "Acquire"
			loaded = nil
			info = nil
			dataStore:UpdateAsync(key, function(old: any)
				local raw, lock = ProfileSchema.Unpack(old)
				decision = StorePolicy.LockDecision(lock, jobId, os.time(), P.SessionLockTimeout, waited, P.LoadWaitForLock)
				if decision == "Wait" then
					return nil -- leave the document untouched; try again shortly
				end
				local profile, reconcileInfo = ProfileSchema.Reconcile(raw, player.UserId)
				loaded = profile
				info = reconcileInfo
				if reconcileInfo.Newer then
					return nil -- never rewrite data from a newer build
				end
				return ProfileSchema.Pack(profile, { JobId = jobId, Time = os.time() })
			end)
		end)
		if not ok then
			failure = err or "load failed"
			break
		end
		if decision == "Wait" then
			if player.Parent ~= Players or closing then
				failure = "pilot left while the profile was locked"
				break
			end
			task.wait(LOCK_RETRY_INTERVAL)
			continue
		end
		if decision == "Steal" then
			warn(string.format("[Walker] Took over the session lock of %s (stale or held too long by another server).", key))
		end
		result = loaded
		if info then
			local reconcileInfo = info :: ProfileSchema.ReconcileInfo
			if reconcileInfo.Newer then
				readOnly = true
				warn(string.format("[Walker] Profile %s was written by a newer game version (v%d); it is read-only on this server.", key, reconcileInfo.FromVersion))
			elseif #reconcileInfo.Repaired > 0 then
				warn(string.format("[Walker] Profile %s had invalid fields that were reset: %s", key, table.concat(reconcileInfo.Repaired, ", ")))
			end
		end
		break
	end

	if result then
		local entry = makeEntry(player, result, if readOnly then "Offline" else "Online", not readOnly)
		entry.LastWriteAt = os.clock()
		finishLoad(player, entry)
	elseif not storeAvailable then
		loadOffline(player, nil)
	else
		loadOffline(player, failure)
	end
	activeOps -= 1
end

------------------------------------------------------------------------------
-- Public API
------------------------------------------------------------------------------

function Persistence.GetProfile(player: Player): Profile?
	local entry = entries[player]
	if entry and not entry.Released then
		return entry.Data
	end
	return nil
end

function Persistence.WaitForProfile(player: Player, timeout: number?): Profile?
	local existing = Persistence.GetProfile(player)
	if existing then
		return existing
	end
	if player.Parent ~= Players then
		return nil
	end
	local thread = coroutine.running()
	local done = false
	local connection: Signal.Connection
	connection = Persistence.ProfileLoaded:Connect(function(who: Player, profile: Profile)
		if who == player and not done then
			done = true
			connection:Disconnect()
			task.spawn(thread, profile)
		end
	end)
	task.delay(timeout or 30, function()
		if not done then
			done = true
			connection:Disconnect()
			task.spawn(thread, nil)
		end
	end)
	return coroutine.yield()
end

-- Mutates the cached profile and marks it for saving. Returns false when the
-- pilot has no loaded profile. Errors in the mutator are contained and logged.
function Persistence.Update(player: Player, mutator: (Profile) -> ()): boolean
	local entry = entries[player]
	if not entry or entry.Released then
		return false
	end
	local ok, err = pcall(mutator, entry.Data)
	if not ok then
		warn("[Walker] Profile update error for " .. player.Name .. ": " .. tostring(err))
		return false
	end
	entry.Dirty = true
	return true
end

function Persistence.Status(player: Player): Status
	local entry = entries[player]
	if entry then
		return entry.Status
	end
	return "Loading"
end

-- True when this server can write to DataStores.
function Persistence.Available(): boolean
	return storeAvailable and store ~= nil
end

-- Server-wide values (not tied to a pilot), e.g. the admin's default
-- designation. Keys are namespaced "global_<name>". Returns (ok, value).
function Persistence.LoadGlobal(name: string): (boolean, any)
	if not Persistence.Available() then
		return false, nil
	end
	local dataStore = store :: DataStore
	local value: any = nil
	local ok = withRetries("load global " .. name, Enum.DataStoreRequestType.GetAsync, os.clock() + 60, function()
		value = dataStore:GetAsync("global_" .. name)
	end)
	return ok, if ok then value else nil
end

function Persistence.SaveGlobal(name: string, value: any): boolean
	if not Persistence.Available() then
		return false
	end
	local dataStore = store :: DataStore
	return (
		withRetries("save global " .. name, Enum.DataStoreRequestType.UpdateAsync, os.clock() + 60, function()
			dataStore:UpdateAsync("global_" .. name, function()
				return value
			end)
		end)
	)
end

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

local function autosaveLoop()
	while not closing do
		task.wait(P.AutosaveInterval)
		if closing then
			break
		end
		-- Snapshot first: the loop yields between saves while pilots join and leave.
		local due: { Entry } = {}
		for _, entry in entries do
			if not entry.Closing and entry.CanSave then
				if entry.Dirty or StorePolicy.NeedsLockRefresh(entry.LockRefreshedAt, os.time(), P.SessionLockTimeout) then
					table.insert(due, entry)
				end
			end
		end
		for _, entry in due do
			if closing then
				break
			end
			if entry.Closing or not entry.CanSave then
				continue
			end
			local player = entry.Player
			task.spawn(function()
				local ok, err = pcall(save, entry, false, os.clock() + BUDGET_WAIT + P.MaxRetries * StorePolicy.MaxBackoff)
				if not ok then
					warn("[Walker] Autosave error for " .. player.Name .. ": " .. tostring(err))
				end
			end)
			task.wait(AUTOSAVE_STAGGER)
		end
	end
end

function Persistence.Init(_services: { [string]: any })
	jobId = game.JobId
	if jobId == "" then
		-- Studio play sessions have no JobId; use a unique id per session.
		jobId = "studio-" .. HttpService:GenerateGUID(false)
	end
end

function Persistence.Start()
	if game.PlaceId == 0 or game.GameId == 0 then
		goOffline("the place is not published")
	else
		local ok, result = pcall(function()
			return DataStoreService:GetDataStore(P.StoreName)
		end)
		if ok then
			store = result
		else
			goOffline("DataStoreService unavailable (" .. tostring(result) .. ")")
		end
	end

	Players.PlayerAdded:Connect(function(player)
		load(player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(load, player)
	end

	Players.PlayerRemoving:Connect(function(player)
		if loading[player] then
			leftWhileLoading[player] = true
		end
		release(player, os.clock() + SHUTDOWN_BUDGET + P.MaxRetries * StorePolicy.MaxBackoff)
	end)

	game:BindToClose(function()
		closing = true
		local deadline = os.clock() + SHUTDOWN_BUDGET
		shutdownDeadline = deadline
		local remaining: { Player } = {}
		for player in entries do
			table.insert(remaining, player)
		end
		for _, player in remaining do
			task.spawn(release, player, deadline)
		end
		while activeOps > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
		if activeOps > 0 then
			warn(string.format("[Walker] Shutdown: %d profile operation(s) did not finish in time.", activeOps))
		end
	end)

	task.spawn(autosaveLoop)
end

return Persistence
