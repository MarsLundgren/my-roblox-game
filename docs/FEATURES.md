# Feature status

This lists every system in `docs/SPEC.md` and how far it has been taken.

**No system has been played in Roblox Studio yet.** All work so far was done
and checked outside Studio, with these checks:

* the strict type checker (luau-lsp, 0 errors);
* 103 unit tests that run the pure logic under Lune;
* a successful `rojo build` of the place;
* verification of the generated sound files.

The spec only allows **COMPLETE AND TESTED** for features tested in game, so
nothing below is marked that way yet. "Logic tested" means the rules behind a
feature have unit tests. It does not mean the feature has been seen working
in Studio.

Legend:
* **IMPLEMENTED, NOT FULLY TESTED**: the code is written, type-checks and is
  wired end to end, but has not been run in Studio.
* **PARTIAL**: part of the spec is implemented; the gap is listed.
* **NOT IMPLEMENTED**: no code for it yet.

| § | System | Status | Notes |
| --- | --- | --- | --- |
| 1.1 | Cockpit interior | PARTIAL | Console plate, strut, seat, eye point and four display surfaces, built on the rig. The interior is simple geometry, not a modelled cabin. |
| 1.2 | Four cockpit displays | IMPLEMENTED, NOT FULLY TESTED | `Ui/CockpitDisplays`: targeting, systems, damage, navigation with radar. They follow the startup and shutdown stages, and cockpit damage adds interference. Placement on the console has not been checked in Studio. |
| 1.3 | First-person cockpit camera | IMPLEMENTED, NOT FULLY TESTED | `CameraController` cockpit mode (by the builder, not modified here). |
| 1.4 | Cockpit buttons | IMPLEMENTED, NOT FULLY TESTED | `Ui/CockpitControls`: one button per action, using the same path as the keys. Enabled state and reasons come from `Status.ButtonRules` (logic tested). |
| 2 | Targeting and 6-stage lock | IMPLEMENTED, NOT FULLY TESTED | `TargetingController` + `Sim/TargetLock` (logic tested). The server re-checks every lock before it assists a shot or counts toward a lesson. |
| 2.4 | Weapon | IMPLEMENTED, NOT FULLY TESTED | `WeaponController` (client aim and fire) and `Combat` (server: cadence, heat, jams, op-mode rules, projectiles, damage). |
| 3 | Terrain and foot IK | IMPLEMENTED, NOT FULLY TESTED | `WalkerAnimator`, `Sim/GaitPlanner`, `Sim/LegIK`. Gait reach is tested for every mode, reversing, turning on the spot, slopes, steps and ledges (8 tests). |
| 3.5 | Surface effects | IMPLEMENTED, NOT FULLY TESTED | Footstep particles by material (`Effects/SurfaceFx`) and footstep sounds by material. |
| 4.1–4.2 | Component health and functional damage | IMPLEMENTED, NOT FULLY TESTED | `Sim/ComponentModel` (logic tested), enforced on the server. |
| 4.3 | Visual damage | PARTIAL | Smoke and sparks by condition, plus collapse when destroyed. No dents and no detached parts. |
| 5 | Energy shield | IMPLEMENTED, NOT FULLY TESTED | `Sim/ShieldModel` (logic tested), shield bubble visuals and sounds. |
| 6 | Movement modes | IMPLEMENTED, NOT FULLY TESTED | Walk, Standard and Fast, plus crouch. Mode changes blend. Gait parameters per mode. |
| 7 | Jumping | IMPLEMENTED, NOT FULLY TESTED | Server prep, airborne and landing states. Hard landings damage the legs. Animator squat, tuck and landing spring. |
| 8 | Engine startup, shutdown, overheating | IMPLEMENTED, NOT FULLY TESTED | `Sim/EngineModel` and `Sim/HeatModel` (logic tested). The stage tables drive animation, displays and synced sounds. |
| 9 | Emergency mode | IMPLEMENTED, NOT FULLY TESTED | Automatic shutdown at critical temperature or engine failure, restart lockout, alarms, emergency flags on the damage display. |
| 10 | Pilot ID card | IMPLEMENTED, NOT FULLY TESTED | Shown on boarding and when the engine comes online, with real walker and pilot data. The default designation is **RW-7**; admins can change it. |
| 11 | Statistics and XP | IMPLEMENTED, NOT FULLY TESTED | Server `Stats` and `Persistence` (logic tested), Statistics tab, XP and level-up toasts. |
| 12 | Customization (7 presets) | IMPLEMENTED, NOT FULLY TESTED | Customize tab: presets, palettes, lights, markings, attachments. Validated on the server and saved. |
| 13 | Deployment and storage | IMPLEMENTED, NOT FULLY TESTED | Deployment tab → server `Deployment` (pads, cooldowns, distance, clear-pad check, fold and unfold). |
| 14 | Destruction | IMPLEMENTED, NOT FULLY TESTED | Collapse animation and an explosion that is visual only (no map damage, per the spec). The wreck is removed after a set time. |
| 15 | User interface | IMPLEMENTED, NOT FULLY TESTED | HUD, overlay (reticle, contacts, target box, toasts), pilot terminal, cockpit displays. |
| 16 | Audio | IMPLEMENTED, NOT FULLY TESTED | 52 original sounds, generated and verified. **They are not uploaded to Roblox yet, so the game is silent until you run the upload step** (`docs/AUDIO.md`). |
| 17 | Environmental interaction | PARTIAL | Loose props tagged `WalkerReactive` are pushed by moving feet. Water splashes and footstep sounds. No foliage reaction. |
| 18 | Diagnostics and maintenance | IMPLEMENTED, NOT FULLY TESTED | Diagnostics tab with live condition. Repair needs Maintenance mode, the engine off, and the walker on a bay with supply. |
| 19 | Pilot settings | IMPLEMENTED, NOT FULLY TESTED | Settings tab covers every `SettingsSchema` field, saved to the profile. Settings cannot override server rules. |
| 20 | Multiplayer | IMPLEMENTED, NOT FULLY TESTED | Other walkers replicate, animate, can be targeted and can be damaged. Never tested with several clients. |
| 21 | Operational modes | IMPLEMENTED, NOT FULLY TESTED | Combat, Recon, Training and Maintenance, each with rules. Training lessons are counted from real events. There are no invented missions or objectives. |
| 22 | Architecture and state | IMPLEMENTED | See `docs/ARCHITECTURE.md`. The server is authoritative, and client changes cannot bypass damage. |
| 23 | Performance | IMPLEMENTED, NOT FULLY TESTED | Animation levels of detail (full, reduced, hold), pooled bolts, footstep throttling, rate-limited remotes. Not profiled. |

## Not tested or not possible here

* Nothing has been run in Roblox Studio or a live server: no visual check of
  the rig, console placement, camera or HUD layout, and no multiplayer
  session.
* The walker's mesh pieces must be imported into Studio by hand
  (`docs/INSTALL.md` step 2). Until then the game uses simple proxy parts.
* The sounds have not been uploaded, which needs your Roblox account and an
  Open Cloud API key.
* DataStore saving has been tested only against a fake store in unit tests.
