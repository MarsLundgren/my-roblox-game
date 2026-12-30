--!strict
-- Resolution fitting: every docked HUD panel gets a "FitScale" UIScale that
-- multiplies the pilot's UI-scale setting (applied by Widgets on the
-- ScreenGui) with a factor derived from the viewport, so the layout keeps its
-- proportions from phones to 4K. UIScale scales about the panel's
-- AnchorPoint, so panels docked to a screen edge stay docked.

local Workspace = game:GetService("Workspace")

local Geometry = require(script.Parent.Geometry)

local Fit = {}

local scales: { [UIScale]: boolean } = {}
local current = 1
local lastViewport = Vector2.zero

function Fit.Factor(): number
	return current
end

-- Adds a FitScale to a docked panel and returns it.
function Fit.Attach(obj: GuiObject): UIScale
	local scale = Instance.new("UIScale")
	scale.Name = "FitScale"
	scale.Scale = current
	scale.Parent = obj
	scales[scale] = true
	return scale
end

-- Re-evaluates the viewport (cheap when unchanged). Called by UiController.
function Fit.Refresh()
	local camera = Workspace.CurrentCamera
	if camera == nil then
		return
	end
	local viewport = camera.ViewportSize
	if viewport == lastViewport then
		-- Still drop entries whose panels were destroyed.
		for scale in scales do
			if scale.Parent == nil then
				scales[scale] = nil
			end
		end
		return
	end
	lastViewport = viewport
	current = Geometry.FitScale(viewport)
	for scale in scales do
		if scale.Parent then
			scale.Scale = current
		else
			scales[scale] = nil
		end
	end
end

return Fit
