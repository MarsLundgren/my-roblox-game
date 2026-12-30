--!strict
-- Screen docking for HUD panels. Each docked group is a transparent wrapper
-- anchored to a screen edge/corner with a FitScale (see Fit). Spacing that
-- keeps groups apart (e.g. the space reserved above the cockpit button bar)
-- is padding INSIDE the wrapper, so it scales together with the panels and
-- groups never overlap at any resolution or UI-scale setting.

local Fit = require(script.Parent.Fit)

local Dock = {}

-- Shared layout constants (design pixels, before scaling).
Dock.Margin = 10 -- distance from the screen edge
Dock.Gap = 8 -- gap between stacked groups
Dock.ControlsHeight = 64 -- cockpit button bar incl. its hover/tooltip row
Dock.StatusHeight = 58 -- top-centre status strip
Dock.SidePanelWidth = 290

-- Space a bottom-docked group must leave free under itself so it sits above
-- the cockpit button bar.
Dock.AboveControls = Dock.ControlsHeight + Dock.Gap

export type Props = {
	Name: string,
	Parent: Instance,
	Anchor: Vector2, -- e.g. (0, 1) = bottom-left corner
	Position: UDim2, -- where the anchor sits on screen
	Size: Vector2, -- content size in design pixels
	PadTop: number?,
	PadBottom: number?,
	PadLeft: number?,
	PadRight: number?,
}

-- Creates the wrapper; put the group's panels inside it (they fill the area
-- left by the padding).
function Dock.new(props: Props): Frame
	local top = props.PadTop or 0
	local bottom = props.PadBottom or 0
	local left = props.PadLeft or 0
	local right = props.PadRight or 0
	local wrapper = Instance.new("Frame")
	wrapper.Name = props.Name
	wrapper.BackgroundTransparency = 1
	wrapper.BorderSizePixel = 0
	wrapper.AnchorPoint = props.Anchor
	wrapper.Position = props.Position
	wrapper.Size = UDim2.fromOffset(props.Size.X + left + right, props.Size.Y + top + bottom)
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, top)
	padding.PaddingBottom = UDim.new(0, bottom)
	padding.PaddingLeft = UDim.new(0, left)
	padding.PaddingRight = UDim.new(0, right)
	padding.Parent = wrapper
	Fit.Attach(wrapper)
	wrapper.Parent = props.Parent
	return wrapper
end

return Dock
