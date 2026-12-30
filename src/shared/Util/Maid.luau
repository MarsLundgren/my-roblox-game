--!strict
-- Cleanup helper: collects connections, instances, threads and callbacks and
-- releases all of them in Destroy().

local Maid = {}
Maid.__index = Maid

export type Task = RBXScriptConnection | Instance | thread | (() -> ()) | { Destroy: (any) -> () }

export type Maid = typeof(setmetatable({} :: { _tasks: { [any]: Task } }, Maid))

function Maid.new(): Maid
	return setmetatable({ _tasks = {} }, Maid)
end

local function release(job: any)
	local kind = typeof(job)
	if kind == "RBXScriptConnection" then
		job:Disconnect()
	elseif kind == "Instance" then
		job:Destroy()
	elseif kind == "thread" then
		-- Cancelling the currently running thread errors; ignore that case.
		pcall(function()
			task.cancel(job)
		end)
	elseif kind == "function" then
		job()
	elseif kind == "table" then
		local object: { Destroy: (any) -> () } = job
		object:Destroy()
	end
end

-- Adds a task and returns it. Optional key replaces (and releases) a previous task.
function Maid.Add<T>(self: Maid, job: T, key: any?): T
	local k = if key ~= nil then key else (#self._tasks + 1)
	local previous = self._tasks[k]
	self._tasks[k] = job :: any
	if previous ~= nil and previous ~= (job :: any) then
		release(previous)
	end
	return job
end

function Maid.Remove(self: Maid, key: any)
	local previous = self._tasks[key]
	self._tasks[key] = nil
	if previous ~= nil then
		release(previous)
	end
end

function Maid.Destroy(self: Maid)
	local tasks = self._tasks
	self._tasks = {}
	for _, job in tasks do
		release(job)
	end
end

Maid.DoCleaning = Maid.Destroy

return Maid
