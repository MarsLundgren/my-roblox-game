--!strict
-- Per-frame data cache shared by the interface modules. UiController calls
-- Begin() once per RenderStepped; the first module asking for the snapshot
-- reads the walker's attributes, everybody else that frame reuses it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local ComponentModel = require(Shared:WaitForChild("Sim"):WaitForChild("ComponentModel"))
local WalkerQuery = require(Shared:WaitForChild("Util"):WaitForChild("WalkerQuery"))

local FrameData = {}

local frameId = 0
local model: Model? = nil
local now = 0
local snapshot: WalkerQuery.Snapshot? = nil
local snapshotFrame = -1
local effects: ComponentModel.Effects? = nil

-- Starts a new frame for the walker being described (nil = none).
function FrameData.Begin(walker: Model?)
	frameId += 1
	model = walker
	now = WalkerQuery.Now()
end

-- Frame counter (lets modules detect a new frame cheaply).
function FrameData.Frame(): number
	return frameId
end

function FrameData.Model(): Model?
	if model and model.Parent then
		return model
	end
	return nil
end

-- Server time sampled at the start of the frame.
function FrameData.Now(): number
	return now
end

function FrameData.Snapshot(): WalkerQuery.Snapshot?
	if snapshotFrame ~= frameId then
		snapshotFrame = frameId
		local m = FrameData.Model()
		snapshot = if m then WalkerQuery.Snapshot(m) else nil
		effects = nil
	end
	return snapshot
end

-- ComponentModel effects of the current snapshot's health (same derivation as the server).
function FrameData.Effects(): ComponentModel.Effects?
	local s = FrameData.Snapshot()
	if s == nil then
		return nil
	end
	if effects == nil then
		effects = ComponentModel.Effects(s.Health)
	end
	return effects
end

return FrameData
