--!strict
-- Minimal synchronous signal for intra-context communication (client systems
-- talking to each other, server services talking to each other).

local Signal = {}
Signal.__index = Signal

export type Connection = { Connected: boolean, Disconnect: (Connection) -> () }

export type Signal = typeof(setmetatable({} :: { _handlers: { [number]: (...any) -> () }, _nextId: number }, Signal))

function Signal.new(): Signal
	return setmetatable({ _handlers = {}, _nextId = 0 }, Signal)
end

function Signal.Connect(self: Signal, handler: (...any) -> ()): Connection
	self._nextId += 1
	local id = self._nextId
	self._handlers[id] = handler
	local connection = { Connected = true } :: any
	function connection.Disconnect(conn: Connection)
		if conn.Connected then
			conn.Connected = false
			self._handlers[id] = nil
		end
	end
	return connection
end

function Signal.Once(self: Signal, handler: (...any) -> ()): Connection
	local connection: Connection
	connection = self:Connect(function(...)
		connection:Disconnect()
		handler(...)
	end)
	return connection
end

function Signal.Fire(self: Signal, ...: any)
	-- Snapshot so handlers may disconnect while firing.
	local snapshot = {}
	for id, handler in self._handlers do
		snapshot[id] = handler
	end
	for _, handler in snapshot do
		local ok, err = pcall(handler, ...)
		if not ok then
			warn("[Walker] signal handler error: " .. tostring(err))
		end
	end
end

function Signal.Destroy(self: Signal)
	table.clear(self._handlers)
end

return Signal
