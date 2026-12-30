--!nocheck
-- Lune test runner. Loads the rojo-built place (build/test.rbxl), runs every
-- tests/*.spec.luau file and reports results. Game ModuleScripts are executed
-- from the place with a Roblox-like environment (script, require, game,
-- datatypes, task) so modules load exactly as they are laid out in Studio.
--
-- Usage: tools/test/run.sh [name-filter]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local stdio = require("@lune/stdio")
local taskLib = require("@lune/task")

local PLACE = process.env.WALKER_TEST_PLACE or "build/test.rbxl"
local filter = process.args[1]

local game = roblox.deserializePlace(fs.readFile(PLACE))

local DATATYPES = {
	"Axes", "BrickColor", "CFrame", "Color3", "ColorSequence", "ColorSequenceKeypoint", "Content",
	"Enum", "Faces", "Font", "Instance", "NumberRange", "NumberSequence", "NumberSequenceKeypoint",
	"PhysicalProperties", "Ray", "Rect", "Region3", "Region3int16", "UDim", "UDim2", "Vector2",
	"Vector2int16", "Vector3", "Vector3int16", "Random",
}

local baseEnv = {}
for _, name in DATATYPES do
	local value = roblox[name]
	if value ~= nil then
		baseEnv[name] = value
	end
end
baseEnv.game = game
baseEnv.workspace = game:GetService("Workspace")
baseEnv.task = taskLib
baseEnv.warn = function(...)
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = tostring(select(i, ...))
	end
	stdio.ewrite("[warn] " .. table.concat(parts, " ") .. "\n")
end
baseEnv.tick = os.clock
baseEnv.time = os.clock

local moduleCache = {}
local loading = {}

local function requireInstance(instance)
	if type(instance) == "string" then
		-- allow "ReplicatedStorage.Walker.Sim.X" style paths for convenience
		local current = game
		for part in string.gmatch(instance, "[^%.]+") do
			current = if current == game then game:GetService(part) else current:FindFirstChild(part)
			assert(current, "module path not found: " .. instance)
		end
		instance = current
	end
	assert(typeof(instance) == "Instance" and instance.ClassName == "ModuleScript", "require expects a ModuleScript, got " .. tostring(instance))
	local cached = moduleCache[instance]
	if cached ~= nil then
		return cached.value
	end
	if loading[instance] then
		error("require cycle detected at " .. instance:GetFullName(), 2)
	end
	loading[instance] = true
	local env = table.clone(baseEnv)
	env.script = instance
	env.require = requireInstance
	local chunk = luau.load(instance.Source, { debugName = instance:GetFullName(), environment = env })
	local value = chunk()
	loading[instance] = nil
	moduleCache[instance] = { value = value }
	return value
end

-- Tiny assertion library ------------------------------------------------------
local results = { passed = 0, failed = 0, failures = {} }

local function fmt(v)
	if type(v) == "string" then
		return string.format("%q", v)
	end
	return tostring(v)
end

local function makeT(fileName)
	local t = {}
	t.require = requireInstance
	t.game = game
	t.roblox = roblox
	t.env = baseEnv
	function t.test(name, fn)
		if filter and not string.find(fileName .. " " .. name, filter, 1, true) then
			return
		end
		local ok, err = xpcall(fn, debug.traceback)
		if ok then
			results.passed += 1
		else
			results.failed += 1
			table.insert(results.failures, fileName .. " :: " .. name .. "\n    " .. tostring(err))
		end
	end
	function t.eq(actual, expected, msg)
		if actual ~= expected then
			error(string.format("%sexpected %s, got %s", if msg then msg .. ": " else "", fmt(expected), fmt(actual)), 2)
		end
	end
	function t.near(actual, expected, eps, msg)
		eps = eps or 1e-6
		local diff
		if typeof(actual) == "Vector3" then
			diff = (actual - expected).Magnitude
		else
			diff = math.abs(actual - expected)
		end
		if not (diff <= eps) then
			error(string.format("%sexpected %s ± %s, got %s", if msg then msg .. ": " else "", fmt(expected), tostring(eps), fmt(actual)), 2)
		end
	end
	function t.truthy(v, msg)
		if not v then
			error((msg or "expected truthy value") .. ", got " .. fmt(v), 2)
		end
	end
	function t.falsy(v, msg)
		if v then
			error((msg or "expected falsy value") .. ", got " .. fmt(v), 2)
		end
	end
	function t.throws(fn, msg)
		local ok = pcall(fn)
		if ok then
			error(msg or "expected an error", 2)
		end
	end
	return t
end

local specs = {}
for _, name in fs.readDir("tests") do
	if string.sub(name, -10) == ".spec.luau" then
		table.insert(specs, name)
	end
end
table.sort(specs)

for _, name in specs do
	local source = fs.readFile("tests/" .. name)
	local env = table.clone(baseEnv)
	local ok, err = pcall(function()
		local chunk = luau.load(source, { debugName = name, environment = env })
		local body = chunk()
		body(makeT(name))
	end)
	if not ok then
		results.failed += 1
		table.insert(results.failures, name .. " :: <load>\n    " .. tostring(err))
	end
end

for _, failure in results.failures do
	stdio.ewrite("FAIL " .. failure .. "\n")
end
print(string.format("%d passed, %d failed", results.passed, results.failed))
if results.failed > 0 then
	process.exit(1)
end
