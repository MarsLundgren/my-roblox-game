# Walker Simulator – Architecture

This document is the contract every system is built against. If code and this
document disagree, fix one of them; do not let them drift.

## 1. Layout

| Rojo path | In game | Kind |
|---|---|---|
| `src/shared` | `ReplicatedStorage.Walker` | ModuleScripts used by both sides |
| `src/server` | `ServerScriptService.WalkerServer` | `init.server.luau` = Script, children = ModuleScripts |
| `src/client` | `StarterPlayer.StarterPlayerScripts.WalkerClient` | `init.client.luau` = LocalScript, children = ModuleScripts |
| (Studio) | `ReplicatedStorage.WalkerAssets` | Imported meshes (`WalkerMeshes` model) and other Studio-made assets. Rojo ignores unknown children here, so syncing never deletes imported assets. |
| (runtime) | `Workspace.Walkers` | Folder with every deployed walker model (created by the server) |
| (runtime) | `ReplicatedStorage.WalkerRemotes` | Remotes (created by the server, see `Net/Remotes`) |

### Require conventions

* Inside `src/shared`: relative requires only, `require(script.Parent.Config)`.
* Server modules: `local Shared = ReplicatedStorage.Walker` then `require(Shared.Sim.ComponentModel)`;
  server-local modules via `script.Parent.X` (modules live directly in `WalkerServer` or in its subfolders).
* Client modules: `local Shared = ReplicatedStorage:WaitForChild("Walker")` then
  `require(Shared:WaitForChild("Config"))` (client replication can lag; `WaitForChild` is cheap once loaded).
* **No require cycles.** Services reach each other through the registry table passed to `Init` (below), never by requiring each other at load time. Leaf modules (Registry, Types, shared modules) may be required directly.
* Every file starts with `--!strict`. Remote payloads arrive as `any`/`unknown` and are validated with `Net/Guard` before use.

## 2. State model

`State/VehicleState` defines two layered machines plus derived conditions:

* **PowerState** `STORED → DEPLOYING → STANDBY → STARTING → OPERATIONAL → SHUTTING_DOWN → STANDBY`, `STANDBY → STOWING → STORED`, any deployed state `→ DESTROYED`, `DESTROYED → STORED` (wreck cleanup). Transitions not in the table are rejected.
* **MotionState** (meaningful while OPERATIONAL) `IDLE, MOVING, CROUCHING, JUMP_PREP, AIRBORNE, LANDING` with its own transition table.
* **Conditions**: OVERHEATING (engine temp ≥ `Config.Engine.OverheatTemp`), DAMAGED (any component below `DamagedThreshold`), EMERGENCY (`ComponentModel.Effects(...).Emergency`).
* The display `State` attribute is `VehicleState.Display(power, motion, conditions)`, giving the spec's state list (STORED, DEPLOYING, STANDBY, STARTING, OPERATIONAL, MOVING, CROUCHING, JUMPING, AIRBORNE, LANDING, OVERHEATING, DAMAGED, EMERGENCY, SHUTTING_DOWN, DESTROYED, plus STOWING).

Only `VehicleController` (server) changes PowerState/MotionState, always through
`VehicleController.SetPower(record, to)` / `SetMotion(record, to)`, which check
`VehicleState.CanTransition*` and return `false` on an invalid transition.

## 3. The walker model

Built by `Rig/RigBuilder` (shared, so the client customization preview uses the
identical builder). Model space: origin on the ground under the hip midpoint,
`-Z` forward, `+X` pilot's right, `+Y` up, 1 stud per manifest unit × `Config.Rig.Scale`.

```
Workspace.Walkers
  Walker_<WalkerId>            Model, PrimaryPart = Root, all walker attributes (see Attributes.luau)
    Root                       Part, invisible box Config.Rig.RootSize at RootOffset. The only collider.
      RootAttachment           Attachment (centre)
      Drive                    LinearVelocity (Attachment0 = RootAttachment, World, PerAxis force limits)
      Upright                  AlignOrientation (OneAttachment, yaw-only target)
    Segments                   Folder
      Hull, Seat, Pelvis, Gun, LeftThigh, LeftCalf, LeftShin, LeftFoot, LeftPistonUpper,
      LeftPistonLower, Right…  Part per segment: invisible, Massless, CanCollide/CanTouch/CanQuery false,
                               size 0.2, CFrame = model CFrame * CFrame.new(Manifest pivot * scale).
                               Motor6D "Joint" inside each segment part: Part0 = parent segment part
                               (Root for Hull), Part1 = this segment, C0 = offset between pivots, C1 = identity.
    Pieces                     Folder of visual parts (MeshParts cloned from WalkerMeshes, or proxy Parts).
                               Each: Massless, CanCollide false, CanTouch false, CanQuery true,
                               attributes Component / Segment / Paint, welded (Weld) to its segment part.
    Cockpit                    Folder: Console (original dashboard parts welded to Hull) with four display
                               parts "DisplayTargeting", "DisplaySystems", "DisplayDamage", "DisplayNavigation"
                               (front face = Enum.NormalId.Back towards the pilot; see RigBuilder.DisplayFace),
                               PilotSeat (Seat, CanTouch false so it never auto-seats), attachment "EyePoint".
    Gun muzzle                 Attachment "Muzzle" inside the Gun segment part at Manifest.Anchors.Muzzle.
    Shield                     Part "ShieldBubble" (Ball, ForceField material, CanCollide/CanQuery false,
                               Transparency 1 while inactive) welded to Root.
    Lights                     Attachments with SpotLights "Headlight*" on the Hull (Paint = "Light").
    Cosmetics                  Folder created by Rig/Cosmetics (markings, attachments).
    FX                         Folder clients may fill locally (never replicated back).
```

Animation is client-side only: each client sets `Motor6D.Transform` for every
walker it can see (`WalkerAnimator`). The server never animates; server-side
hit detection therefore uses the rest pose of the legs (documented limitation).

When `ReplicatedStorage.WalkerAssets.WalkerMeshes` is missing, RigBuilder builds
**proxy geometry** from the manifest bounds so the game still works; the model
gets `UsingProxyMeshes = true` and the server prints one warning explaining how to
import the meshes (docs/INSTALL.md).

### RigBuilder API (`src/shared/Rig/RigBuilder.luau`)

```lua
export type Rig = {
	Model: Model,
	Root: BasePart,
	Segments: { [string]: BasePart },   -- by segment name
	Motors: { [string]: Motor6D },      -- motor whose Part1 is that segment ("Hull" motor: Root -> Hull)
	RestC0: { [string]: CFrame },       -- C0 of each motor at rest (animators multiply Transform on top)
	Pieces: { BasePart },
	Seat: Seat,
	EyePoint: Attachment,
	Muzzle: Attachment,
	Displays: { [string]: BasePart },   -- "Targeting" | "Systems" | "Damage" | "Navigation"
	ShieldBubble: BasePart,
	Headlights: { SpotLight },
	UsingProxy: boolean,
	Scale: number,
}
RigBuilder.Build(options: { Name: string?, Scale: number?, Preview: boolean? }): Rig
	-- Preview = true: no Root physics constraints, no seat, everything Anchored, for ViewportFrames.
RigBuilder.FromModel(model: Model): Rig?   -- re-discovers the Rig table from an existing walker model (clients)
RigBuilder.DisplayFace: Enum.NormalId
RigBuilder.MeshSource(): Model?            -- the WalkerMeshes model, if imported
```

### Cosmetics API (`src/shared/Rig/Cosmetics.luau`)

```lua
Cosmetics.Apply(rig: RigBuilder.Rig, selection: Customization.Selection, info: { UnitNumber: string, Tally: number })
	-- recolours pieces by their Paint attribute, sets light colours, rebuilds markings
	-- (decals/SurfaceGuis on the hull) and attachment models (original simple-part designs:
	-- SensorMast, SideLamps, ArmorSkirts, AntennaExtension, PowerCells). Idempotent.
```

## 4. Server

`init.server.luau` requires every service module, builds the `services` table
`{ [Name] = module }`, calls `module.Init(services)` on each in the order below, then `module.Start()` on each.
`Init` must not yield. Each service is a table with those two functions plus its API.

| Service | File | Responsibility |
|---|---|---|
| WalkerRegistry | `WalkerRegistry.luau` | (leaf, no Init) id/model/owner/pilot lookup, `Added`/`Removed` signals |
| Persistence | `Services/Persistence.luau` | DataStore profiles, session lock, retries, autosave, BindToClose, offline fallback |
| Stats | `Services/Stats.luau` | authoritative statistics, XP awards with dedupe, recent activity, history |
| Admin | `Services/Admin.luau` | admin checks, designation/classification editing with text filtering |
| Customization | `Services/Customization.luau` | validate/apply/save customization, apply to deployed walker |
| SettingsService | `Services/SettingsService.luau` | sanitise and save pilot settings |
| WalkerFactory | `Services/WalkerFactory.luau` | build walker models and records (RigBuilder + Cosmetics + attributes) |
| VehicleController | `Services/VehicleController.luau` | the authority: state machines, sims, piloting, commands, damage, attributes |
| Combat | `Services/Combat.luau` | firing, projectiles, hit resolution, targets, lock validation |
| Deployment | `Services/Deployment.luau` | pads, deploy/store, duplicate prevention, wreck cleanup |
| Mission | `Services/Mission.luau` | operational modes, scan, training lessons, maintenance repairs |
| Environment | `Services/Environment.luau` | reactive props near walkers (server physics) |
| TestRange | `Services/TestRange.luau` | builds the demonstration range when `Config.TestRange.Enabled` |
| CommandRouter | `Services/CommandRouter.luau` | owns the remotes: rate limits, validation, dispatch, error isolation |

### Service APIs (call through `services.<Name>`)

```lua
-- Persistence
Persistence.GetProfile(player): Profile?             -- nil until loaded
Persistence.WaitForProfile(player, timeout): Profile?
Persistence.Update(player, mutator: (Profile) -> ())  -- mutates the cached profile, marks dirty
Persistence.Status(player): "Online" | "Offline" | "Loading"
Persistence.ProfileLoaded: Signal (player, profile)
-- Profile = {
--   Version: number,
--   Stats: { TimePiloted, Distance, Deployments, ShotsFired, Hits, TargetsDestroyed, WalkersDestroyed,
--            TimesDestroyed, Jumps, Repairs, LessonsCompleted, EngineStarts } (numbers),
--   XP: number,
--   Lessons: { [lessonId]: boolean },
--   Recent: { { Time: number, Text: string } },          -- capped Config.Progression.RecentActivityLimit
--   History: { { Start: number, End: number, Distance: number, TimePiloted: number, Hits: number, XP: number } },
--   Customization: string (Customization.Encode) ,
--   Settings: { [string]: any } (SettingsSchema),
--   Serial: string,                                       -- stable per pilot, "WR-xxxxxx"
-- }

-- Stats
Stats.Add(player, stat: string, amount: number)        -- increments a profile stat (validated name)
Stats.Award(player, kind: string, dedupeKey: string?, multiplier: number?)  -- XP from Config.Progression.Awards
Stats.Activity(player, text: string)                   -- adds a recent-activity line
Stats.SendProfile(player)                              -- pushes Notify "Profile" to that player

-- Admin
Admin.IsAdmin(player): boolean
Admin.DefaultDesignation(): (string, string)           -- designation, classification for new deployments

-- Customization
Customization.Get(player): Selection
Customization.ApplyToRecord(record)                    -- used by WalkerFactory and after changes

-- SettingsService
SettingsService.Get(player): { [string]: any }

-- WalkerFactory
WalkerFactory.Create(owner: Player, cframe: CFrame): WalkerRecord   -- registered, Power = STORED -> caller sets DEPLOYING
WalkerFactory.Remove(record)                           -- destroys model, cleans maid, unregisters

-- VehicleController
VehicleController.SetPower(record, to: PowerState): boolean
VehicleController.SetMotion(record, to: MotionState): boolean
VehicleController.HandleCommand(player, record, command: string, args: {[string]: any}): (boolean, string?)
VehicleController.SetAim(player, record, yaw: number, pitch: number)
VehicleController.ApplyDamage(record, component: string, amount: number, source: { Player: Player?, Kind: string, Position: Vector3? }): number  -- returns damage applied after shield
VehicleController.Board(player, record): (boolean, string?)
VehicleController.Unboard(record, reason: string?)
VehicleController.Destroy(record, cause: string)
VehicleController.Notify(player, text: string, level: "Info"|"Warning"|"Critical"|"Success")
VehicleController.CanControl(player, record): boolean  -- is pilot and walker not destroyed
VehicleController.RefreshHealth(record)                -- recompute Effects/flags/attributes after an external
                                                       -- health change (repairs); fires ComponentFailed/Destroyed as needed
VehicleController.Events: { [string]: Signal }        -- see "Server events" below

-- Combat
Combat.Fire(player, record, args): (boolean, string?)  -- called by VehicleController.HandleCommand "Fire"
Combat.RegisterTarget(model: Model)                     -- training targets (TestRange) and any WalkerTarget tag
Combat.ValidateLock(record, targetId: string): (boolean, string?)  -- target alive, in range, inside the gun cone
Combat.Events: { Fired: Signal, Hit: Signal, TargetDestroyed: Signal }

-- Deployment
Deployment.Deploy(player, padId: string?): (boolean, string?)
Deployment.Store(player): (boolean, string?)
Deployment.Pads(): { { Id: string, Name: string, Position: Vector3, Clear: boolean } }

-- Mission
Mission.SetOpMode(player, record, mode: string): (boolean, string?)
Mission.Scan(player, record): (boolean, string?)
Mission.Repair(player, record, component: string): (boolean, string?)
Mission.LockAchieved(player, record, targetId: string): (boolean, string?)
Mission.Lessons(player): { { Id, Title, Description, Progress, Goal, Complete } }

-- TestRange
TestRange.Pads(): { BasePart }, TestRange.Bays(): { BasePart }
```

### Server events (`VehicleController.Events`, all `Util/Signal`)

`PowerChanged(record, from, to)`, `MotionChanged(record, from, to)`, `Boarded(record, player)`,
`Unboarded(record, player)`, `EngineStarted(record)`, `Jumped(record)`, `Landed(record)`,
`ModeChanged(record, mode)`, `CrouchChanged(record, on)`, `ShieldChanged(record, active)`,
`ComponentDamaged(record, component, amount, source)`, `ComponentFailed(record, component)`,
`Destroyed(record, cause, source)`, `Moved(record, distance)` (per second while piloted, clamped).
Combat: `Fired(record, shooter)`, `Hit(record?, targetModel?, shooter, damage, component?)`,
`TargetDestroyed(targetModel, shooter)`.

Statistics ownership (prevents double counting): **Stats** listens to the VehicleController and Combat
events and is the only module that counts piloting time, distance, jumps, engine starts, shots, hits,
targets destroyed, walkers destroyed and times destroyed (and awards the matching XP). **Mission** calls
`Stats.Add`/`Stats.Award` directly for lessons and repairs; **Deployment** for deployments. Nobody else
touches statistics or XP.

### VehicleController loop (Heartbeat)

For each record: step EngineModel (demand from mode/speed/firing), HeatModel, ShieldModel (modifiers from
`ComponentModel.Effects`, op mode, power), recompute Effects when health changes, derive conditions, run the
startup/shutdown sequence stages (`EngineModel.StageAt`) and write `SequenceStage`, detect airborne/landing
from replicated Root position (downward ray from the root), update `SpeedLimit`/`TurnLimit`/`JumpPower`,
run the movement guard (speed over `SpeedLimit * MovementSpeedTolerance` accumulates violations; at the limit
the server takes network ownership back for 2 s and returns the walker to its last valid position),
emergency auto-shutdown at `CriticalTemp`, destruction when `Effects.Destroyed`. Continuous attributes are
written at `Config.Network.AttributeRate` Hz and only when changed beyond a small epsilon; discrete
attributes are written immediately.

### Piloting

* Boarding: `ProximityPrompt` "BOARD" on the seat (server). Only the owner (or an admin) may board, only in
  STANDBY, only if the seat is empty and the player is alive. The server calls `Seat:Sit(humanoid)`, sets
  `PilotUserId`, player attribute `PilotingWalker`.
* Network ownership: Root anchored except while OPERATIONAL / JUMPING. On OPERATIONAL the server unanchors
  the root and calls `Root:SetNetworkOwner(pilot)`; otherwise ownership returns to the server.
* Exit (`Exit` command or forced): only when `VehicleState.CanPilotExit` (engine off) or destroyed; the server
  breaks the SeatWeld and places the character `Config.Deployment.ExitClearance` studs to the side.
* Jump: client sends `Jump`; server checks `CanStartJump`, cooldown, `Effects.JumpAvailable`, engine
  running and not critical; sets `JUMP_PREP`, after `Config.Jump.PrepTime` sets `AIRBORNE` and
  `JumpPower`; the pilot client applies the launch velocity when it sees `AIRBORNE`. The server declares
  `LANDING` when the root is back within stand height and not rising, then `IDLE` after `LandingTime`.
  `MaxAirTime` is a safety net.

## 5. Client

`init.client.luau` waits for `game:IsLoaded()`, starts `Net`, `WalkerWatcher` and `ProfileStore`, requires the
controllers, calls `Init(controllers)` then `Start()` on each, in this order:

| Controller | File | Responsibility |
|---|---|---|
| SettingsController | `Controllers/SettingsController.luau` | local settings, apply, debounce-save via `Net.Request("SaveSettings")` |
| AudioController | `Controllers/AudioController.luau` | every sound (engine loops, footsteps, weapons, alarms, UI) |
| InputController | `Controllers/InputController.luau` | bindings while piloting, intents, cursor mode, sinks Space/Shift |
| CameraController | `Controllers/CameraController.luau` | external + cockpit cameras, transitions, shake, FOV |
| PilotController | `Controllers/PilotController.luau` | local physics drive for the piloted walker (network owner) |
| WalkerAnimator | `Controllers/WalkerAnimator.luau` | gait + IK + aim + sequences for every visible walker |
| EffectsController | `Controllers/EffectsController.luau` | bolts, impacts, explosions, dust/splash, damage FX, shield, lights |
| TargetingController | `Controllers/TargetingController.luau` | candidate selection, lock sequence, switching |
| WeaponController | `Controllers/WeaponController.luau` | aim solution, gun limits, fire requests, local recoil |
| UiController | `Ui/UiController.luau` | creates every interface module and routes data to them |

Client shared helpers: `Net.luau` (remotes), `WalkerWatcher.luau` (walker discovery, piloted/owned
walker), `Ui/Widgets.luau` (UI building blocks), shared `Util/WalkerQuery` (attribute snapshot).

### Client controller APIs (through the `controllers` table passed to `Init`)

```lua
SettingsController.Get(key: string): any
SettingsController.Set(key: string, value: any)          -- sanitised, applied, saved (debounced)
SettingsController.Changed: Signal (key, value)

AudioController.Play(name: string, options: { Parent: Instance?, Position: Vector3?, Volume: number?, Pitch: number? }?)
AudioController.UiSound(name: string)                    -- registered with Widgets.SetSoundHandler

InputController.Intent(): { Throttle: number, Turn: number, FireHeld: boolean, LockHeld: boolean }
InputController.CursorMode(): boolean                    -- true while the mouse cursor is free
InputController.SetCursorOverride(reason: string, on: boolean)  -- e.g. menus force a free cursor while open
InputController.Trigger(name: string)                   -- fire an action as if its key was pressed (UI buttons)
InputController.Action: Signal (name: string)           -- "Jump","Crouch","CycleMode","Shield","Camera","Engine",
                                                         -- "Exit","Scan","Diagnostics","Menu","SwitchTarget","Cursor"

CameraController.Mode(): "External" | "Cockpit"
CameraController.SetMode(mode)
CameraController.Shake(amount: number)                  -- scaled by the CameraShake setting
CameraController.AimRay(): Ray                          -- ray through the screen centre (or cursor)

PilotController.LocalVelocity(): Vector3
PilotController.Grounded(): boolean

WalkerAnimator.Footstep: Signal (model, side, position, normal, material, water, landing)
WalkerAnimator.GunWorldCFrame(model): CFrame?           -- animated gun frame (for muzzle effects)
WalkerAnimator.MuzzleWorldPosition(model): Vector3?

EffectsController.Explosion(position: Vector3, size: number)

TargetingController.State(): {
	Stage: "None"|"Detected"|"Acquiring"|"Locking"|"Locked"|"Lost",
	Target: Model?, TargetId: string?, Progress: number, LockProgress: number,
	Distance: number?, Name: string?, Class: string?, Health: number?, MaxHealth: number?,
	ScreenPosition: Vector2?, Hostile: boolean }
TargetingController.Changed: Signal (stage)

WeaponController.Aim(): { GunYaw: number, GunPitch: number, Limited: boolean, AimPoint: Vector3, GunPoint: Vector3 }
WeaponController.Fired: Signal ()
```

Client shared helpers also include `ProfileStore.luau` (cache of the server's `Profile` snapshot,
`Changed` signal, `Refresh()`).

### Action routing (who handles each `InputController.Action`)

| Action | Handler | Result |
|---|---|---|
| Engine, CycleMode, Crouch, Jump, Shield, Scan, Exit | PilotController | `Net.Command(...)` (`Engine {On}`, `MoveMode {Mode}`, `Crouch {On}`, `Jump`, `Shield {On}`, `Scan`, `Exit`) |
| Camera | CameraController | toggle External / Cockpit |
| SwitchTarget | TargetingController | next candidate |
| Menu, Diagnostics | UiController → MenuController | toggle menu / diagnostics tab |
| Cursor | InputController itself | toggles cursor mode |
| Fire (held), Lock (held) | `Intent()` read by WeaponController / TargetingController | |

UI buttons call `InputController.Trigger(name)` so a button and its hotkey always do the same thing.

### Conventions

* Gun aim: `AimYaw` > 0 turns the gun to the pilot's **left** (rotation about +Y), `AimPitch` > 0 raises it
  (rotation about +X). Gun motor `Transform = CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)`.
  Limits: `|yaw| ≤ Config.Rig.GunYawLimit`, `-GunPitchDown ≤ pitch ≤ GunPitchUp` (degrees).
* For the piloted walker the animator uses `WeaponController.Aim()` (local, responsive); for everybody
  else it uses the `AimYaw`/`AimPitch` attributes.
* Times in attributes (`*At`, `*Until`) are `workspace:GetServerTimeNow()` values on both sides.
* Hull frame: the walker's yaw-only frame at the model origin; `Root.CFrame * CFrame.new(-RootOffset)`
  gives the model origin while standing.

UI modules (`src/client/Ui/*`) each export `new(controllers, screen?) -> { Update: (dt) -> (), Destroy: () -> () }`
; `UiController` owns them and drives `Update` from one RenderStepped connection.
`Ui/MenuController.luau` exports `new(controllers) -> { Update(self, dt), Destroy(self), Toggle(self, tab: string?), IsOpen(self): boolean }`
with tabs "Cockpit", "Mission", "Diagnostics", "Deployment", "Customization", "Statistics", "Settings".
Every interface reads real data: attributes via `WalkerQuery.Snapshot`, profile via `Notify "Profile"`,
targeting from `TargetingController`. Buttons send real commands and show disabled states with a reason
when the server would refuse.

## 6. Networking and security

* `CommandRouter` validates every remote: argument types (`Net/Guard`), per-player token buckets
  (`Net/RateLimiter`, `Config.Network`), that the player pilots `walkerId` (or owns it, for owner-level
  commands), state (`VehicleState` capability checks) and value ranges. Handlers are wrapped in `pcall`;
  errors are logged server-side and the client gets `{ Ok = false, Error = "..." }`.
* The client never sends health, damage, heat, energy, XP or stats. It sends intents only.
* The pilot owns the walker's physics (smooth control); the movement guard bounds what that can achieve.
* Customization and settings are validated against fixed lists/ranges; designations are filtered with
  `TextService` and editable by admins only.
* Training lessons and XP only advance from server-observed events (lock achievement is re-validated:
  the target must be in range and inside the gun cone of the claiming walker).

## 7. Persistence

One DataStore (`Config.Persistence.StoreName`), key `pilot_<UserId>`, `UpdateAsync` with retries and
exponential backoff, DataStore budget checks, a session lock (`SessionJobId`, `LockedAt`) to prevent two
servers from writing the same profile, autosave every `AutosaveInterval` s, save on leave and in
`BindToClose`. If DataStores are unavailable (Studio without API access) the server keeps an in-memory
profile, marks persistence "Offline", and the UI says so instead of pretending to save.

## 8. Audio

`src/shared/Audio/SoundLibrary.luau` defines every sound by name (asset id from the generated
`Audio/SoundIds.luau`, volume, looping, roll-off, pitch variation). Sounds are synthesised by
`tools/audio/generate.py` into `assets/audio/*.ogg` and uploaded with `tools/audio/upload.py`
(Roblox Open Cloud), which writes `SoundIds.luau`. Missing ids are skipped silently after one warning,
never replaced with placeholder ids.

## 9. Testing

* `tools/check/analyze.sh`: `rojo sourcemap` + `luau-lsp analyze` with Roblox definitions over `src/`.
* `tests/*.spec.luau` run with Lune (`tools/test/run.sh`): pure modules (state machine, damage, shield,
  heat, engine, lock, IK, gait, customization, settings, rate limiter, guard, experience) plus a Roblox-API
  shim for module loading.
* `rojo build` must succeed.
* `docs/TESTING.md` lists the in-Studio QA checklist and what each automated check covers.
