--!strict
-- Training lesson progress rules (pure). The Mission service feeds it events it has
-- observed on the server (engine start, movement, jumps, validated locks, destroyed
-- training targets, shield activation) and only while the walker is in Training
-- mode; this module turns them into per-lesson progress. Nothing here trusts a client.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)

local LessonRules = {}

-- Distance (studs) a single movement report must cover for its gait mode to count as
-- "used while moving".
LessonRules.ModeMinDistance = 2
-- Distance (studs) that must be covered while crouched to pass the crouch lesson.
LessonRules.CrouchGoal = 10

export type Definition = { Id: string, Title: string, Description: string, Goal: number }

export type Event = {
	Kind: string, -- "EngineStarted" | "Moved" | "Jumped" | "LockAchieved" | "TargetDestroyed" | "ShieldActivated"
	Distance: number?,
	MoveMode: string?,
	Crouch: boolean?,
}

export type Change = { Id: string, Progress: number, Goal: number, Complete: boolean, JustCompleted: boolean }

export type Entry = { Id: string, Title: string, Description: string, Progress: number, Goal: number, Complete: boolean }

export type State = {
	Progress: { [string]: number }, -- raw (may be fractional for distances)
	Complete: { [string]: boolean },
	ModesUsed: { [string]: boolean },
}

local definitions: { Definition } = {}
local byId: { [string]: Definition } = {}

for _, lesson in Config.Training.Lessons do
	local raw = lesson :: any
	local goal: number
	if raw.Id == "modes" then
		goal = #Config.Movement.ModeOrder
	elseif raw.Id == "crouch" then
		goal = LessonRules.CrouchGoal
	elseif type(raw.Goal) == "number" and raw.Goal > 0 then
		goal = raw.Goal
	else
		goal = 1
	end
	local definition: Definition = { Id = raw.Id, Title = raw.Title, Description = raw.Description, Goal = goal }
	table.insert(definitions, definition)
	byId[definition.Id] = definition
end

function LessonRules.Definitions(): { Definition }
	return table.clone(definitions)
end

function LessonRules.Get(id: string): Definition?
	return byId[id]
end

function LessonRules.new(completed: { [string]: boolean }?): State
	local state: State = { Progress = {}, Complete = {}, ModesUsed = {} }
	for _, definition in definitions do
		state.Progress[definition.Id] = 0
		state.Complete[definition.Id] = false
	end
	if completed then
		for id, done in completed do
			if done == true then
				LessonRules.MarkComplete(state, id)
			end
		end
	end
	return state
end

-- Progress as shown to the pilot (whole units, capped at the goal).
local function shown(state: State, definition: Definition): number
	if state.Complete[definition.Id] then
		return definition.Goal
	end
	return math.min(definition.Goal, math.floor((state.Progress[definition.Id] or 0) + 1e-6))
end

-- Marks a lesson complete (e.g. completed in an earlier session). Returns true if it changed.
function LessonRules.MarkComplete(state: State, id: string): boolean
	local definition = byId[id]
	if not definition or state.Complete[id] then
		return false
	end
	state.Complete[id] = true
	state.Progress[id] = definition.Goal
	return true
end

-- Sets the raw progress of a lesson, recording a change when the shown value moves.
local function advance(state: State, changes: { Change }, id: string, raw: number)
	local definition = byId[id]
	if not definition or state.Complete[id] then
		return
	end
	local before = shown(state, definition)
	state.Progress[id] = math.max(state.Progress[id] or 0, raw)
	local after = shown(state, definition)
	if after >= definition.Goal then
		state.Complete[id] = true
		state.Progress[id] = definition.Goal
		table.insert(changes, { Id = id, Progress = definition.Goal, Goal = definition.Goal, Complete = true, JustCompleted = true })
	elseif after ~= before then
		table.insert(changes, { Id = id, Progress = after, Goal = definition.Goal, Complete = false, JustCompleted = false })
	end
end

-- Applies one server-observed event. Returns the lessons whose shown progress changed.
function LessonRules.Apply(state: State, event: Event): { Change }
	local changes: { Change } = {}
	local kind = event.Kind
	if kind == "EngineStarted" then
		advance(state, changes, "startup", (state.Progress.startup or 0) + 1)
	elseif kind == "Moved" then
		local distance = event.Distance
		if type(distance) ~= "number" or distance ~= distance or distance <= 0 then
			return changes
		end
		advance(state, changes, "walk", (state.Progress.walk or 0) + distance)
		local mode = event.MoveMode
		if distance >= LessonRules.ModeMinDistance and type(mode) == "string" and table.find(Config.Movement.ModeOrder, mode :: any) then
			state.ModesUsed[mode] = true
			local count = 0
			for _ in state.ModesUsed do
				count += 1
			end
			advance(state, changes, "modes", count)
		end
		if event.Crouch == true then
			advance(state, changes, "crouch", (state.Progress.crouch or 0) + distance)
		end
	elseif kind == "Jumped" then
		advance(state, changes, "jump", (state.Progress.jump or 0) + 1)
	elseif kind == "LockAchieved" then
		advance(state, changes, "lock", (state.Progress.lock or 0) + 1)
	elseif kind == "TargetDestroyed" then
		advance(state, changes, "weapons", (state.Progress.weapons or 0) + 1)
	elseif kind == "ShieldActivated" then
		advance(state, changes, "shield", (state.Progress.shield or 0) + 1)
	end
	return changes
end

-- Lesson list for the interface, in Config order.
function LessonRules.List(state: State): { Entry }
	local out: { Entry } = {}
	for _, definition in definitions do
		table.insert(out, {
			Id = definition.Id,
			Title = definition.Title,
			Description = definition.Description,
			Progress = shown(state, definition),
			Goal = definition.Goal,
			Complete = state.Complete[definition.Id] == true,
		})
	end
	return out
end

return LessonRules
