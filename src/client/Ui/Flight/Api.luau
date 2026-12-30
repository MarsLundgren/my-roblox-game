--!strict
-- Defensive access to the client controllers (passed to every UI module as
-- the loosely typed `controllers` table). Each call is isolated with pcall so
-- one failing controller can never take the whole interface down; failures
-- are reported once per method. Results are validated and typed here so the
-- interface modules can rely on their shape.

local Api = {}

export type TargetState = {
	Stage: string, -- "None" | "Detected" | "Acquiring" | "Locking" | "Locked" | "Lost"
	Target: Model?,
	TargetId: string?,
	Progress: number,
	LockProgress: number,
	Distance: number?,
	Name: string?,
	Class: string?,
	Health: number?,
	MaxHealth: number?,
	ScreenPosition: Vector2?,
	Hostile: boolean,
}

export type AimInfo = {
	GunYaw: number,
	GunPitch: number,
	Limited: boolean,
	AimPoint: Vector3,
	GunPoint: Vector3,
}

local warned: { [string]: boolean } = {}

local function report(key: string, err: any)
	if not warned[key] then
		warned[key] = true
		warn(string.format("[WalkerUi] %s failed: %s", key, tostring(err)))
	end
end

-- Calls controllers[name][method](...) (dot-call). Returns ok, result.
function Api.Call(controllers: any, name: string, method: string, ...: any): (boolean, any)
	local controller = if type(controllers) == "table" then controllers[name] else nil
	if type(controller) ~= "table" then
		return false, nil
	end
	local fn = controller[method]
	if type(fn) ~= "function" then
		return false, nil
	end
	local ok, result = pcall(fn, ...)
	if not ok then
		report(name .. "." .. method, result)
		return false, nil
	end
	return true, result
end

local function num(v: any, default: number): number
	return if type(v) == "number" and v == v then v else default
end

local function optNum(v: any): number?
	return if type(v) == "number" and v == v then v else nil
end

local function optStr(v: any): string?
	return if type(v) == "string" then v else nil
end

local NO_TARGET: TargetState = {
	Stage = "None",
	Target = nil,
	TargetId = nil,
	Progress = 0,
	LockProgress = 0,
	Distance = nil,
	Name = nil,
	Class = nil,
	Health = nil,
	MaxHealth = nil,
	ScreenPosition = nil,
	Hostile = false,
}

-- TargetingController.State(), validated. Never nil.
function Api.TargetState(controllers: any): TargetState
	local ok, raw = Api.Call(controllers, "TargetingController", "State")
	if not ok or type(raw) ~= "table" then
		return NO_TARGET
	end
	local target = raw.Target
	local screen = raw.ScreenPosition
	return {
		Stage = if type(raw.Stage) == "string" then raw.Stage else "None",
		Target = if typeof(target) == "Instance" and (target :: Instance):IsA("Model") then target :: Model else nil,
		TargetId = optStr(raw.TargetId),
		Progress = math.clamp(num(raw.Progress, 0), 0, 1),
		LockProgress = math.clamp(num(raw.LockProgress, 0), 0, 1),
		Distance = optNum(raw.Distance),
		Name = optStr(raw.Name),
		Class = optStr(raw.Class),
		Health = optNum(raw.Health),
		MaxHealth = optNum(raw.MaxHealth),
		ScreenPosition = if typeof(screen) == "Vector2" then screen :: Vector2 else nil,
		Hostile = raw.Hostile == true,
	}
end

-- WeaponController.Aim(), validated. Nil when unavailable.
function Api.Aim(controllers: any): AimInfo?
	local ok, raw = Api.Call(controllers, "WeaponController", "Aim")
	if not ok or type(raw) ~= "table" then
		return nil
	end
	if typeof(raw.GunPoint) ~= "Vector3" or typeof(raw.AimPoint) ~= "Vector3" then
		return nil
	end
	return {
		GunYaw = num(raw.GunYaw, 0),
		GunPitch = num(raw.GunPitch, 0),
		Limited = raw.Limited == true,
		AimPoint = raw.AimPoint :: Vector3,
		GunPoint = raw.GunPoint :: Vector3,
	}
end

-- "External" | "Cockpit" (External when the camera controller is unavailable).
function Api.CameraMode(controllers: any): string
	local ok, mode = Api.Call(controllers, "CameraController", "Mode")
	if ok and type(mode) == "string" then
		return mode
	end
	return "External"
end

function Api.CursorMode(controllers: any): boolean
	local ok, on = Api.Call(controllers, "InputController", "CursorMode")
	return ok and on == true
end

-- Velocity of the piloted walker as the local physics sees it; falls back to
-- the root's assembly velocity (replicated for walkers we do not own).
function Api.Velocity(controllers: any, model: Model?): Vector3
	local ok, v = Api.Call(controllers, "PilotController", "LocalVelocity")
	if ok and typeof(v) == "Vector3" then
		return v :: Vector3
	end
	local root = if model then model.PrimaryPart else nil
	if root then
		return root.AssemblyLinearVelocity
	end
	return Vector3.zero
end

-- Grounded state from the local physics, nil when unavailable.
function Api.Grounded(controllers: any): boolean?
	local ok, grounded = Api.Call(controllers, "PilotController", "Grounded")
	if ok and type(grounded) == "boolean" then
		return grounded
	end
	return nil
end

-- Fires an InputController action (exactly what the hotkey does).
function Api.Trigger(controllers: any, action: string)
	Api.Call(controllers, "InputController", "Trigger", action)
end

-- Connects to a signal that may be a Util/Signal or an RBXScriptSignal and
-- returns a disconnect function (for Maid), or nil if the signal is missing.
function Api.Connect(signal: any, handler: (...any) -> ()): (() -> ())?
	if signal == nil then
		return nil
	end
	local ok, connection = pcall(function()
		return signal:Connect(handler)
	end)
	if not ok or connection == nil then
		return nil
	end
	return function()
		pcall(function()
			connection:Disconnect()
		end)
	end
end

-- The controller's signal field (e.g. Signal(controllers, "InputController", "Action")).
function Api.Signal(controllers: any, name: string, field: string): any
	local controller = if type(controllers) == "table" then controllers[name] else nil
	if type(controller) ~= "table" then
		return nil
	end
	return controller[field]
end

return Api
