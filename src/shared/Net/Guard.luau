--!strict
-- Input validation helpers for remote payloads. Every remote handler validates
-- with these before touching game state. All functions are pure.

local Guard = {}

local MAX_COORD = 1e6

function Guard.IsFiniteNumber(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

function Guard.Number(value: any, min: number, max: number): number?
	if not Guard.IsFiniteNumber(value) then
		return nil
	end
	if value < min or value > max then
		return nil
	end
	return value
end

function Guard.Boolean(value: any): boolean?
	if type(value) == "boolean" then
		return value
	end
	return nil
end

function Guard.String(value: any, maxLength: number): string?
	if type(value) ~= "string" then
		return nil
	end
	if #value == 0 or #value > maxLength then
		return nil
	end
	if not utf8.len(value) then
		return nil
	end
	return value
end

function Guard.OneOf<T>(value: any, options: { T }): T?
	for _, option in options do
		if value == option then
			return option
		end
	end
	return nil
end

function Guard.Vector3(value: any, maxMagnitude: number?): Vector3?
	if typeof(value) ~= "Vector3" then
		return nil
	end
	local v = value :: Vector3
	if not (Guard.IsFiniteNumber(v.X) and Guard.IsFiniteNumber(v.Y) and Guard.IsFiniteNumber(v.Z)) then
		return nil
	end
	local limit = maxMagnitude or MAX_COORD
	if math.abs(v.X) > limit or math.abs(v.Y) > limit or math.abs(v.Z) > limit then
		return nil
	end
	return v
end

function Guard.Table(value: any, maxKeys: number?): { [any]: any }?
	if type(value) ~= "table" then
		return nil
	end
	local limit = maxKeys or 32
	local count = 0
	for _ in value do
		count += 1
		if count > limit then
			return nil
		end
	end
	return value
end

-- Integer index into a list (1-based), e.g. palette selections.
function Guard.Index(value: any, length: number): number?
	if not Guard.IsFiniteNumber(value) then
		return nil
	end
	if value % 1 ~= 0 or value < 1 or value > length then
		return nil
	end
	return value
end

-- Upper-case designation text: letters, digits, space, dash, slash, dot.
function Guard.DesignationText(value: any, maxLength: number): string?
	local text = Guard.String(value, maxLength)
	if not text then
		return nil
	end
	local upper = string.upper(text)
	if string.find(upper, "[^%w %-/%.]") then
		return nil
	end
	upper = string.gsub(upper, "^%s+", "")
	upper = string.gsub(upper, "%s+$", "")
	if #upper == 0 then
		return nil
	end
	return upper
end

return Guard
