--!strict
-- Client cache of the local pilot's profile as sent by the server
-- (Notify "Profile"). Interfaces read statistics, XP, lessons, customization
-- and settings from here; nothing in it is ever sent back as truth.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Signal = require(Shared:WaitForChild("Util"):WaitForChild("Signal"))
local Net = require(script.Parent.Net)

local ProfileStore = {}

export type Lesson = { Id: string, Title: string, Description: string, Progress: number, Goal: number, Complete: boolean }

export type Profile = {
	Stats: { [string]: number },
	Session: { [string]: number },
	Level: number,
	XP: number,
	IntoLevel: number,
	Next: number,
	Lessons: { Lesson },
	Recent: { { Time: number, Text: string } },
	History: { { [string]: number } },
	Customization: { [string]: any }?,
	Settings: { [string]: any },
	Persistence: string, -- "Online" | "Offline" | "Loading"
	IsAdmin: boolean,
	Serial: string,
}

-- Fired with (profile: Profile) whenever a new profile snapshot arrives.
ProfileStore.Changed = Signal.new()

local current: Profile? = nil
local started = false

local function coerce(data: { [string]: any }): Profile
	local function tbl(v: any): any
		return if type(v) == "table" then v else {}
	end
	local function n(v: any, d: number): number
		return if type(v) == "number" and v == v then v else d
	end
	return {
		Stats = tbl(data.Stats),
		Session = tbl(data.Session),
		Level = n(data.Level, 1),
		XP = n(data.XP, 0),
		IntoLevel = n(data.IntoLevel, 0),
		Next = n(data.Next, 0),
		Lessons = tbl(data.Lessons),
		Recent = tbl(data.Recent),
		History = tbl(data.History),
		Customization = if type(data.Customization) == "table" then data.Customization :: { [string]: any } else nil,
		Settings = tbl(data.Settings),
		Persistence = if type(data.Persistence) == "string" then data.Persistence else "Loading",
		IsAdmin = data.IsAdmin == true,
		Serial = if type(data.Serial) == "string" then data.Serial else "",
	}
end

local function accept(data: any)
	if type(data) ~= "table" then
		return
	end
	current = coerce(data)
	ProfileStore.Changed:Fire(current)
end

function ProfileStore.Start()
	if started then
		return
	end
	started = true
	Net.Notify:Connect(function(kind: string, data: { [string]: any })
		if kind == "Profile" then
			accept(data)
		end
	end)
	task.spawn(ProfileStore.Refresh)
end

-- Asks the server for a fresh snapshot (also delivered through Changed).
function ProfileStore.Refresh()
	local response = Net.Request("GetProfile")
	if response.Ok and type(response.Data) == "table" then
		accept(response.Data)
	end
end

function ProfileStore.Get(): Profile?
	return current
end

return ProfileStore
