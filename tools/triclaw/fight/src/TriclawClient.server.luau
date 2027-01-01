-- Runs in every player's game and plays the clip the server asks for.
if not game:IsLoaded() then
	game.Loaded:Wait()
end
local model = script.Parent.Parent
local folder = model:WaitForChild("Animations")
for _, name in { "Idle", "Walk", "Sprint", "Latch", "Attack1", "Attack2", "Attack3", "Death" } do
	folder:WaitForChild(name, 5)
end
model:WaitForChild("AnimationController"):WaitForChild("Animator")
local tracks = require(model:WaitForChild("TriclawAnimator")).load(model)

-- Idle always plays underneath, so a clip that ends settles into it instead of a stiff pose.
if tracks.Idle then
	tracks.Idle:Play(0)
end

local current
local function pace()
	if current and (current.Name == "Walk" or current.Name == "Sprint") then
		current:AdjustSpeed(model:GetAttribute("Pace") or 1)
	end
end

local function play()
	local name = model:GetAttribute("Clip") or "Idle"
	if current then
		current:Stop(0.2)
	end
	current = if name ~= "Idle" then tracks[name] else nil -- nil too when it has no id yet
	if current then
		current:Play(0.2)
		pace()
	end
end

model:GetAttributeChangedSignal("Serial"):Connect(play)
model:GetAttributeChangedSignal("Pace"):Connect(pace)
play()
