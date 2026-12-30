--!strict
-- Change-filtered attribute publisher for one instance.
--   Set(name, value)                 discrete value: written immediately, only when it changed.
--   SetContinuous(name, value, eps)  continuous number: queued when it moved more than eps
--                                    from the last written value; written by Flush().
--   Flush()                          writes the queued continuous values (the VehicleController
--                                    calls it at Config.Network.AttributeRate Hz).
-- Keeping a local cache avoids redundant SetAttribute calls (each one replicates).

local AttributeWriter = {}
AttributeWriter.__index = AttributeWriter

export type AttributeWriter = typeof(setmetatable(
	{} :: {
		Target: Instance,
		Cache: { [string]: any },
		Pending: { [string]: number },
	},
	AttributeWriter
))

function AttributeWriter.new(target: Instance): AttributeWriter
	return setmetatable({ Target = target, Cache = {}, Pending = {} }, AttributeWriter)
end

local function isNaN(value: any): boolean
	return type(value) == "number" and value ~= value
end

-- Writes `value` now if it differs from the last written value. Returns true if written.
function AttributeWriter.Set(self: AttributeWriter, name: string, value: any): boolean
	if isNaN(value) then
		return false
	end
	self.Pending[name] = nil
	if self.Cache[name] == value then
		return false
	end
	self.Cache[name] = value
	self.Target:SetAttribute(name, value)
	return true
end

-- Queues a continuous number; it is written at the next Flush if it moved more
-- than `epsilon` away from the last written value.
function AttributeWriter.SetContinuous(self: AttributeWriter, name: string, value: number, epsilon: number)
	if isNaN(value) then
		return
	end
	local last = self.Cache[name]
	if type(last) == "number" and math.abs(last - value) <= epsilon then
		self.Pending[name] = nil
		return
	end
	self.Pending[name] = value
end

-- Writes every queued continuous value. Returns how many attributes were written.
function AttributeWriter.Flush(self: AttributeWriter): number
	local count = 0
	for name, value in self.Pending do
		self.Cache[name] = value
		self.Target:SetAttribute(name, value)
		count += 1
	end
	table.clear(self.Pending)
	return count
end

-- Last written value (or nil).
function AttributeWriter.Get(self: AttributeWriter, name: string): any
	return self.Cache[name]
end

return AttributeWriter
