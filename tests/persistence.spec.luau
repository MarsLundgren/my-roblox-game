-- Persistence: profile schema (defaults, reconcile, migration, caps, serials),
-- DataStore document packing and the session-lock / retry policy.
return function(t)
	local ProfileSchema = t.require("ServerScriptService.WalkerServer.Services.Data.ProfileSchema")
	local StorePolicy = t.require("ServerScriptService.WalkerServer.Services.Data.StorePolicy")
	local Config = t.require("ReplicatedStorage.Walker.Config")
	local Customization = t.require("ReplicatedStorage.Walker.Sim.Customization")
	local SettingsSchema = t.require("ReplicatedStorage.Walker.Sim.SettingsSchema")

	local USER = 123456789

	t.test("defaults are complete and valid", function()
		local p = ProfileSchema.Defaults(USER)
		t.eq(p.Version, ProfileSchema.Version)
		for _, name in ProfileSchema.StatNames do
			t.eq(p.Stats[name], 0, name)
		end
		t.eq(p.XP, 0)
		t.eq(#p.Recent, 0)
		t.eq(#p.History, 0)
		t.truthy(Customization.Decode(p.Customization), "default customization decodes")
		t.eq(p.Settings.MouseSensitivity, SettingsSchema.Defaults().MouseSensitivity)
		t.truthy(ProfileSchema.IsSerial(p.Serial), "serial format " .. p.Serial)
	end)

	t.test("new profile from nil reports New", function()
		local p, info = ProfileSchema.Reconcile(nil, USER)
		t.truthy(info.New)
		t.falsy(info.Migrated)
		t.eq(p.Serial, ProfileSchema.SerialFor(USER))
	end)

	t.test("serial is stable per pilot, formatted and differs between pilots", function()
		local a = ProfileSchema.SerialFor(USER)
		t.eq(a, ProfileSchema.SerialFor(USER), "deterministic")
		t.truthy(string.match(a, "^" .. Config.Identity.SerialPrefix .. "%-%u%u%d%d%d%d$"), a)
		t.eq(#a, #Config.Identity.SerialPrefix + 7)
		local seen = {}
		local distinct = 0
		for id = 1, 200 do
			local s = ProfileSchema.SerialFor(id * 7919 + 13)
			t.truthy(ProfileSchema.IsSerial(s), s)
			if not seen[s] then
				seen[s] = true
				distinct += 1
			end
		end
		t.truthy(distinct >= 199, "serials spread across pilots (" .. distinct .. ")")
		-- very large ids (beyond 2^31) still work
		t.truthy(ProfileSchema.IsSerial(ProfileSchema.SerialFor(8_765_432_109)))
		t.eq(ProfileSchema.UnitNumber("WR-KT4821"), "4821")
	end)

	t.test("reconcile keeps valid data and resets invalid values", function()
		local raw = {
			Version = 1,
			Stats = { Hits = 12, Distance = 840.5, ShotsFired = -3, Jumps = 0 / 0, Bogus = 5, TimePiloted = math.huge },
			XP = 1234.7,
			Lessons = { startup = true, walk = "yes", notALesson = true },
			Serial = "WR-AB1234",
			Settings = { MouseSensitivity = 99, UIScale = 1.1, Unknown = 3 },
			Customization = Customization.Encode(Customization.FromPreset("Veteran")),
			Junk = { a = 1 },
		}
		local p, info = ProfileSchema.Reconcile(raw, USER)
		t.eq(p.Stats.Hits, 12)
		t.near(p.Stats.Distance, 840.5, 1e-9)
		t.eq(p.Stats.ShotsFired, 0, "negative reset")
		t.eq(p.Stats.Jumps, 0, "NaN reset")
		t.eq(p.Stats.TimePiloted, 0, "inf reset")
		t.eq(p.Stats.Bogus, nil, "unknown stat dropped")
		t.eq(p.XP, 1234, "XP floored")
		t.eq(p.Lessons.startup, true)
		t.eq(p.Lessons.walk, nil, "non-true lesson dropped")
		t.eq(p.Lessons.notALesson, nil, "unknown lesson dropped")
		t.eq(p.Serial, "WR-AB1234", "stored serial kept")
		t.eq(p.Settings.MouseSensitivity, 3, "settings clamped")
		t.eq(p.Settings.Unknown, nil)
		t.eq((p :: any).Junk, nil, "unknown top-level key dropped")
		t.eq(Customization.Decode(p.Customization).Preset, "Veteran")
		t.truthy(table.find(info.Repaired, "Stats.ShotsFired"))
		t.truthy(table.find(info.Repaired, "Stats.Jumps"))
		t.falsy(info.Migrated)
		t.falsy(info.Newer)
	end)

	t.test("reconcile repairs wrong container types and bad serial/customization", function()
		local p, info = ProfileSchema.Reconcile({
			Version = 1,
			Stats = "lots",
			Recent = 5,
			History = "x",
			Customization = "garbage|1",
			Serial = "HACKED",
			XP = -50,
		}, USER)
		t.eq(p.Stats.Hits, 0)
		t.eq(#p.Recent, 0)
		t.eq(#p.History, 0)
		t.eq(p.XP, 0)
		t.eq(p.Serial, ProfileSchema.SerialFor(USER))
		t.truthy(Customization.Decode(p.Customization))
		for _, field in { "Stats", "Recent", "History", "Customization", "Serial", "XP" } do
			t.truthy(table.find(info.Repaired, field), "repaired " .. field)
		end
	end)

	t.test("arrays are capped and malformed entries dropped", function()
		local recent = {}
		for i = 1, Config.Progression.RecentActivityLimit + 10 do
			table.insert(recent, { Time = 1000 - i, Text = "line " .. i })
		end
		table.insert(recent, 2, { Time = "bad", Text = "x" })
		local history = {}
		for i = 1, Config.Progression.HistoryLimit + 5 do
			table.insert(history, { Start = i, End = i + 1, Distance = i, TimePiloted = 1, Hits = 0, XP = 2 })
		end
		table.insert(history, { Start = 1, End = 2, Distance = -1, TimePiloted = 1, Hits = 0, XP = 0 })
		local p = ProfileSchema.Reconcile({ Version = 1, Recent = recent, History = history }, USER)
		t.eq(#p.Recent, Config.Progression.RecentActivityLimit)
		t.eq(p.Recent[1].Text, "line 1")
		t.eq(p.Recent[2].Text, "line 2", "malformed entry skipped")
		t.eq(#p.History, Config.Progression.HistoryLimit)
		t.eq(p.History[#p.History].Start, Config.Progression.HistoryLimit + 5, "newest history kept")
		t.eq(p.History[1].Start, 6, "oldest history dropped")
	end)

	t.test("activity text is truncated on a UTF-8 boundary", function()
		local long = string.rep("é", 80) -- 160 bytes
		local p = ProfileSchema.Reconcile({ Version = 1, Recent = { { Time = 5, Text = long } } }, USER)
		t.eq(#p.Recent, 1)
		t.truthy(#p.Recent[1].Text <= ProfileSchema.MaxActivityText)
		t.truthy(utf8.len(p.Recent[1].Text) ~= nil, "valid utf8")
		local q = ProfileSchema.Defaults(USER)
		ProfileSchema.PushActivity(q, 10, "first")
		ProfileSchema.PushActivity(q, 11, "second")
		t.eq(q.Recent[1].Text, "second", "newest first")
		ProfileSchema.PushActivity(q, 12, "")
		t.eq(#q.Recent, 2, "empty text ignored")
	end)

	t.test("migration from an unversioned document", function()
		local legacy = {
			Stats = { Hits = 4 },
			XP = 90,
			Lessons = { "startup", "jump", 7 },
			Customization = { Primary = 3, Secondary = 4, Accent = 5, Light = 2, Marking = "Chevrons", Attachments = { "SideLamps" } },
		}
		local p, info = ProfileSchema.Reconcile(legacy, USER)
		t.truthy(info.Migrated)
		t.eq(info.FromVersion, 0)
		t.eq(p.Version, ProfileSchema.Version)
		t.eq(p.Lessons.startup, true)
		t.eq(p.Lessons.jump, true)
		local sel = Customization.Decode(p.Customization)
		t.truthy(sel)
		t.eq(sel.Marking, "Chevrons")
		t.eq(sel.Primary, 3)
		t.eq(p.Stats.Hits, 4)
		t.eq(p.XP, 90)
		t.eq(legacy.Lessons[1], "startup", "input not mutated")
	end)

	t.test("documents from a newer schema are flagged read-only", function()
		local _, info = ProfileSchema.Reconcile({ Version = ProfileSchema.Version + 1, XP = 10 }, USER)
		t.truthy(info.Newer)
		t.falsy(info.Migrated)
	end)

	t.test("persistent award keys are validated and capped", function()
		local awarded = {}
		for i = 1, ProfileSchema.MaxAwardedKeys + 20 do
			awarded["LessonComplete:k" .. i] = i
		end
		awarded[string.rep("x", 200)] = 5
		awarded.bad = "time"
		local p = ProfileSchema.Reconcile({ Version = 1, Awarded = awarded }, USER)
		local count = 0
		for _ in p.Awarded do
			count += 1
		end
		t.eq(count, ProfileSchema.MaxAwardedKeys)
		t.eq(p.Awarded["LessonComplete:k1"], nil, "oldest evicted")
		t.truthy(p.Awarded["LessonComplete:k" .. (ProfileSchema.MaxAwardedKeys + 20)], "newest kept")
		t.eq(p.Awarded.bad, nil)
	end)

	t.test("document pack/unpack round trip and bare profiles", function()
		local p = ProfileSchema.Defaults(USER)
		local doc = ProfileSchema.Pack(p, { JobId = "job-a", Time = 100 })
		local raw, lock = ProfileSchema.Unpack(doc)
		t.eq(raw, p)
		t.eq(lock.JobId, "job-a")
		t.eq(lock.Time, 100)
		local released = ProfileSchema.Pack(p, nil)
		local _, noLock = ProfileSchema.Unpack(released)
		t.eq(noLock, nil)
		local bare = { Version = 1, XP = 5 }
		t.eq(ProfileSchema.Unpack(bare), bare)
		local _, badLock = ProfileSchema.Unpack({ Profile = p, SessionLock = { JobId = 5, Time = "x" } })
		t.eq(badLock, nil, "malformed lock ignored")
		t.eq(ProfileSchema.Unpack("text"), nil)
	end)

	t.test("history push keeps the newest entries", function()
		local p = ProfileSchema.Defaults(USER)
		for i = 1, Config.Progression.HistoryLimit + 3 do
			ProfileSchema.PushHistory(p, { Start = i, End = i, Distance = 0, TimePiloted = 0, Hits = 0, XP = 0 })
		end
		t.eq(#p.History, Config.Progression.HistoryLimit)
		t.eq(p.History[1].Start, 4)
	end)

	t.test("session lock decisions", function()
		local timeout, maxWait = 300, 12
		t.eq(StorePolicy.LockDecision(nil, "me", 1000, timeout, 0, maxWait), "Acquire")
		t.eq(StorePolicy.LockDecision({ JobId = "me", Time = 990 }, "me", 1000, timeout, 0, maxWait), "Acquire")
		t.eq(StorePolicy.LockDecision({ JobId = "other", Time = 990 }, "me", 1000, timeout, 0, maxWait), "Wait")
		t.eq(StorePolicy.LockDecision({ JobId = "other", Time = 990 }, "me", 1000, timeout, 12, maxWait), "Steal", "waited long enough")
		t.eq(StorePolicy.LockDecision({ JobId = "other", Time = 600 }, "me", 1000, timeout, 0, maxWait), "Steal", "stale lock")
		t.eq(StorePolicy.LockDecision({ JobId = "other", Time = 5000 }, "me", 1000, timeout, 0, maxWait), "Steal", "future lock")
	end)

	t.test("saves only while owning the lock", function()
		t.truthy(StorePolicy.CanSave(false, nil, "me"), "deleted document may be rewritten")
		t.truthy(StorePolicy.CanSave(true, { JobId = "me", Time = 1 }, "me"))
		t.falsy(StorePolicy.CanSave(true, { JobId = "other", Time = 1 }, "me"), "stolen lock")
		t.falsy(StorePolicy.CanSave(true, nil, "me"), "released by someone else")
	end)

	t.test("exponential backoff is capped", function()
		t.near(StorePolicy.BackoffDelay(1, 1.5), 1.5, 1e-9)
		t.near(StorePolicy.BackoffDelay(2, 1.5), 3, 1e-9)
		t.near(StorePolicy.BackoffDelay(3, 1.5), 6, 1e-9)
		t.near(StorePolicy.BackoffDelay(10, 1.5), StorePolicy.MaxBackoff, 1e-9)
		t.near(StorePolicy.BackoffDelay(4, 1.5, 5), 5, 1e-9)
		t.truthy(StorePolicy.NeedsLockRefresh(0, 100, 300))
		t.falsy(StorePolicy.NeedsLockRefresh(0, 99, 300))
	end)

	t.test("DataStore error classification", function()
		t.eq(StorePolicy.ClassifyError("502: API Services rejected request with error. Error code: 0 Reason: Studio access to APIs is not allowed."), "Unavailable")
		t.eq(StorePolicy.ClassifyError("403: Cannot write to DataStore from studio if API access is not enabled."), "Unavailable")
		t.eq(StorePolicy.ClassifyError("You must publish this place to the web to access DataStore."), "Unavailable")
		t.eq(StorePolicy.ClassifyError("105: Serialized value converted byte size exceeds max size 64*1024 bytes."), "Invalid")
		t.eq(StorePolicy.ClassifyError("304: UpdateAsync request dropped. Request was throttled."), "Transient")
		t.eq(StorePolicy.ClassifyError("502: API Services rejected request with error. HTTP 500 (Internal Server Error)"), "Transient")
		t.eq(StorePolicy.ClassifyError(nil), "Transient")
	end)
end
