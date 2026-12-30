--!strict
-- Visual language for every walker interface: dark translucent angular panels,
-- cyan / green system accents, amber warnings, red emergencies.

local Theme = {}

Theme.Colors = {
	Background = Color3.fromRGB(8, 14, 20),
	Panel = Color3.fromRGB(12, 22, 30),
	PanelAlt = Color3.fromRGB(18, 32, 42),
	Stroke = Color3.fromRGB(46, 120, 140),
	Primary = Color3.fromRGB(90, 220, 255), -- cyan
	Secondary = Color3.fromRGB(110, 255, 170), -- green
	Text = Color3.fromRGB(210, 236, 244),
	TextDim = Color3.fromRGB(120, 156, 168),
	Warning = Color3.fromRGB(255, 190, 70),
	Danger = Color3.fromRGB(255, 70, 60),
	Disabled = Color3.fromRGB(70, 82, 90),
	Good = Color3.fromRGB(110, 255, 170),
	Shield = Color3.fromRGB(120, 200, 255),
	Heat = Color3.fromRGB(255, 140, 60),
	Locked = Color3.fromRGB(255, 70, 60),
}

Theme.Transparency = {
	Panel = 0.22,
	PanelAlt = 0.35,
	Stroke = 0.15,
	Overlay = 0.55,
}

Theme.Fonts = {
	Title = Font.new("rbxasset://fonts/families/Michroma.json", Enum.FontWeight.Regular),
	Body = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Medium),
	Bold = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Bold),
}

Theme.TextSize = {
	Small = 12,
	Body = 14,
	Large = 18,
	Title = 16,
	Huge = 28,
}

Theme.Spacing = 6
Theme.StrokeThickness = 1.2
Theme.CornerBracket = 10 -- length of the angular corner brackets in pixels

-- Colour for a 0..1 condition (component health, shield, etc.).
function Theme.ConditionColor(fraction: number): Color3
	if fraction <= 0 then
		return Theme.Colors.Disabled
	elseif fraction < 0.25 then
		return Theme.Colors.Danger
	elseif fraction < 0.6 then
		return Theme.Colors.Warning
	end
	return Theme.Colors.Good
end

-- Colour for a 0..1 heat / temperature fraction (higher is worse).
function Theme.HeatColor(fraction: number): Color3
	if fraction >= 0.9 then
		return Theme.Colors.Danger
	elseif fraction >= 0.65 then
		return Theme.Colors.Warning
	end
	return Theme.Colors.Primary
end

return Theme
