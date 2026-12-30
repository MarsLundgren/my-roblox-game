--!strict
-- Target lock sequence:
--   None -> Detected -> Acquiring -> Locking -> Locked, and Lost when a lock
--   (or a lock attempt) breaks. Pure state machine driven by the client's
--   targeting controller; the server re-validates any lock used for firing.

local TargetLock = {}
TargetLock.__index = TargetLock

export type Stage = "None" | "Detected" | "Acquiring" | "Locking" | "Locked" | "Lost"

export type Params = {
	AcquireTime: number,
	LockTime: number,
	LostGrace: number,
	LostDisplayTime: number,
}

export type Input = {
	Candidate: string?, -- target under the crosshair (or selected by switching)
	CandidateInCone: boolean, -- candidate still inside the sticky cone and range
	LockHeld: boolean, -- pilot is requesting a lock
	Available: boolean, -- targeting system online and walker able to lock
}

export type TargetLock = typeof(setmetatable(
	{} :: {
		Params: Params,
		Stage: Stage,
		Target: string?,
		Progress: number, -- 0..1 within the current stage (Acquiring / Locking)
		LockProgress: number, -- 0..1 overall lock progress for UI
		_outOfCone: number,
		_lostTimer: number,
		_stageTime: number,
	},
	TargetLock
))

function TargetLock.new(params: Params): TargetLock
	return setmetatable({
		Params = params,
		Stage = "None" :: Stage,
		Target = nil :: string?,
		Progress = 0,
		LockProgress = 0,
		_outOfCone = 0,
		_lostTimer = 0,
		_stageTime = 0,
	}, TargetLock)
end

local function setStage(self: TargetLock, stage: Stage): Stage?
	if self.Stage == stage then
		return nil
	end
	self.Stage = stage
	self._stageTime = 0
	self.Progress = 0
	return stage
end

function TargetLock.Reset(self: TargetLock)
	self.Stage = "None"
	self.Target = nil
	self.Progress = 0
	self.LockProgress = 0
	self._outOfCone = 0
	self._lostTimer = 0
	self._stageTime = 0
end

-- Advances the sequence. Returns the new stage if it changed this step.
function TargetLock.Update(self: TargetLock, dt: number, input: Input): Stage?
	local p = self.Params
	self._stageTime += dt
	local attempting = self.Stage == "Acquiring" or self.Stage == "Locking" or self.Stage == "Locked"

	if not input.Available then
		if attempting then
			self.Target = nil
			self.LockProgress = 0
			self._lostTimer = p.LostDisplayTime
			return setStage(self, "Lost")
		end
		self.Target = nil
		self.LockProgress = 0
		if self.Stage == "Lost" then
			self._lostTimer -= dt
			if self._lostTimer > 0 then
				return nil
			end
		end
		return setStage(self, "None")
	end

	if attempting then
		-- Lock attempts follow the locked target, not the crosshair.
		local sameTarget = input.Candidate == self.Target
		if not input.LockHeld then
			-- Pilot released the lock: no "lost" warning, just back to detection.
			self.Target = input.Candidate
			self.LockProgress = 0
			return setStage(self, if input.Candidate then "Detected" else "None")
		end
		if not sameTarget or not input.CandidateInCone then
			self._outOfCone += dt
			if self._outOfCone > p.LostGrace or (not sameTarget and input.Candidate == nil and self.Stage ~= "Locked") then
				self.Target = nil
				self.LockProgress = 0
				self._outOfCone = 0
				self._lostTimer = p.LostDisplayTime
				return setStage(self, "Lost")
			end
		else
			self._outOfCone = 0
		end

		if self.Stage == "Acquiring" then
			self.Progress = math.clamp(self._stageTime / math.max(p.AcquireTime, 1e-3), 0, 1)
			self.LockProgress = self.Progress * 0.2
			if self.Progress >= 1 then
				return setStage(self, "Locking")
			end
		elseif self.Stage == "Locking" then
			self.Progress = math.clamp(self._stageTime / math.max(p.LockTime, 1e-3), 0, 1)
			self.LockProgress = 0.2 + self.Progress * 0.8
			if self.Progress >= 1 then
				self.LockProgress = 1
				return setStage(self, "Locked")
			end
		else
			self.LockProgress = 1
		end
		return nil
	end

	if self.Stage == "Lost" then
		self._lostTimer -= dt
		if self._lostTimer > 0 then
			return nil
		end
	end

	if input.Candidate then
		self.Target = input.Candidate
		if input.LockHeld and input.CandidateInCone then
			self._outOfCone = 0
			return setStage(self, "Acquiring")
		end
		return setStage(self, "Detected")
	end

	self.Target = nil
	self.LockProgress = 0
	return setStage(self, "None")
end

return TargetLock
