--!strict
-- Server-side record types shared by the walker services.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local VehicleState = require(Shared.State.VehicleState)
local ShieldModel = require(Shared.Sim.ShieldModel)
local HeatModel = require(Shared.Sim.HeatModel)
local EngineModel = require(Shared.Sim.EngineModel)
local ComponentModel = require(Shared.Sim.ComponentModel)
local Customization = require(Shared.Sim.Customization)
local Maid = require(Shared.Util.Maid)
local RigBuilder = require(Shared.Rig.RigBuilder)

local Types = {}

-- One deployed walker. Owned by WalkerRegistry; mutated only by
-- VehicleController (state, sims, attributes) and the services it delegates to.
export type WalkerRecord = {
	Id: string,
	Serial: string,
	Model: Model,
	Root: BasePart,
	Rig: RigBuilder.Rig,
	Seat: Seat,
	OwnerUserId: number,
	Owner: Player?,
	Pilot: Player?,

	Designation: string,
	Classification: string,
	Customization: Customization.Selection,

	Power: VehicleState.PowerState,
	Motion: VehicleState.MotionState,
	PowerChangedAt: number, -- server time (workspace:GetServerTimeNow())
	MotionChangedAt: number,
	SequenceStage: string,

	MoveMode: string,
	Crouch: boolean,
	OpMode: string,
	OpModeChangedAt: number,

	Health: ComponentModel.Health,
	Effects: ComponentModel.Effects,
	Shield: ShieldModel.State,
	Heat: HeatModel.State,
	Engine: EngineModel.State,

	AimYaw: number,
	AimPitch: number,
	LastFireAt: number,
	ShotsFired: number,
	WeaponJammedUntil: number,
	EngineRestartAt: number,
	JumpReadyAt: number,
	ScanUntil: number,
	ScanReadyAt: number,
	Repairing: string,

	-- Movement guard bookkeeping
	LastGuardPosition: Vector3,
	LastGuardTime: number,
	Violations: number,

	DestroyedAt: number?,
	Maid: Maid.Maid,
}

return Types
