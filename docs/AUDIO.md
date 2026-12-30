# Audio

Every sound in this project is original. `tools/audio/generate.py` synthesises
them from scratch with numpy (oscillators, filtered noise, FM, modal synthesis,
envelopes and synthetic reverb). No recordings, samples or third-party sounds
are used, and nothing imitates an existing film or game sound.

## Pipeline

| Step | Command | Output |
| --- | --- | --- |
| Generate | `python3 tools/audio/generate.py` | `assets/audio/*.ogg`, `assets/audio/manifest.json` |
| Verify | `python3 tools/audio/verify.py` | checks decode, duration, peak ceiling, silence, clipping, loop seams |
| Upload | `python3 tools/audio/upload.py --creator-user-id <id>` | Roblox assets, `src/shared/Audio/SoundIds.luau`, `tools/audio/uploaded.json` |
| Ids only | `python3 tools/audio/upload.py --write-ids-only` | regenerates the Luau modules from `uploaded.json` |

Generation is deterministic (fixed seeds, bit-exact Vorbis encoding), so the
upload script re-uploads only sounds whose file changed. Timing-sensitive
sounds (startup, shutdown, deploy, stow, jump charge) read their durations from
`src/shared/Config.luau`; regenerate after changing those values.

Until the sounds are uploaded, `SoundIds.luau` is empty and the game is
silent: `SoundLibrary.Create` returns nil for a sound without an id instead of
playing a placeholder. The client prints one warning about it at start.

## How sounds are used

`src/client/Controllers/AudioController.luau` plays everything. Base volume per
group is in `src/shared/Audio/SoundLibrary.luau`, multiplied by the player's
SOUND VOLUME setting. Cockpit sounds are flat (only the pilot hears them);
everything else is positional on the walker or at the event position.

## Sound list

### Engine

| Name | Length | Loop | Description |
| --- | --- | --- | --- |
| `EmergencyShutdown` | 3.20 s |  | Emergency auto-shutdown at critical temperature: breaker slam with an arc snap, engine cut dead, turbine whine plunging, coolant purge and a final lockout relay. |
| `EngineCooling` | 5.50 s |  | Hot engine cooling after shutdown: housing and exhaust metal ticking as it contracts, a fading vent sigh and a cooling fan spinning down. |
| `EngineFailure` | 3.40 s |  | Catastrophic engine failure: a hard internal bang, misfiring and backfiring pulses grinding to a stall, a collapsing turbine whine and metal-on-metal scraping. |
| `EngineIdleLoop` | 4.00 s | yes | Idling power plant: a loping four-pulse firing knock over a turbine-generator whine, structural rumble, intake air and valve-train ticks. Seamless 4 s loop. |
| `EngineRunLoop` | 4.00 s | yes | The same power plant under load: faster, brighter firing, louder intake roar and a higher, harder turbine whine. Crossfaded with the idle loop by engine load. Seamless 4 s loop. |
| `EngineShutdown` | 4.60 s |  | Shutdown sequence timed to Config.Engine.ShutdownStages: input cut-off relay, engine winding down with slowing, faltering pulses and a falling turbine, actuators settling with a pressure release, displays and bus powering down, standby relay, pilot lock release and the first cooling ticks. |
| `EngineStartup` | 6.55 s |  | Full startup sequence timed to Config.Engine.StartupStages: master relay, capacitor charge, electrical bus contactor and transformer hum, starter motor and turbine spin-up, first ragged ignitions settling into idle, actuator pressurisation and clunks, pilot lock latch. The engine layers hand over to the idle loop at the end. |

### Movement

| Name | Length | Loop | Description |
| --- | --- | --- | --- |
| `CrouchHydraulic` | 1.45 s |  | Crouch / rise: hydraulic actuators driving the legs with pump ripple and motor whine, ending on a soft hydraulic end-stop. |
| `DeployUnfold` | 4.70 s |  | Deployment (Config.Deployment.DeployTime): transport latches releasing, several actuators unfolding the legs and hull in stages with hydraulic pushes and creaks, final locking clunk. |
| `FootstepConcrete` | 1.15 s |  | Heavy foot on concrete or rock: hard crack, gritty scrape and a tight slap echo. |
| `FootstepDirt` | 1.15 s |  | Heavy foot on earth or mud: dull thud, crumbling crunch and loose clods settling. |
| `FootstepGrass` | 1.10 s |  | Heavy foot on grass: muffled thump, crushed-blade rustle and a few stem snaps. |
| `FootstepMetal` | 1.40 s |  | Heavy foot on steel deck: deep thump and a long, bright plate clang. |
| `FootstepSand` | 1.15 s |  | Heavy foot sinking into sand: soft-edged thump and a dense shifting-grain hiss. |
| `FootstepSnow` | 1.10 s |  | Heavy foot compressing snow: muffled thump and a squeaky, packed crunch. |
| `FootstepWater` | 1.40 s |  | Heavy foot plunging into shallow water: muted thump, splash, bubbles and falling droplets. |
| `HydraulicHiss` | 1.25 s |  | Hydraulic valve opening: a valve tick, a pressurised hiss falling in pitch as pressure drops, fluid gurgle, and the valve closing. |
| `JumpCharge` | 0.73 s |  | Jump preparation (Config.Jump.PrepTime): hydraulic pump whine and pressure rising, an accelerating ratchet, the legs groaning under compression, then the valve locking. |
| `JumpLaunch` | 1.50 s |  | Take-off: explosive hydraulic release, a deep push-off thump, steel legs snapping to full extension and the rush of air. |
| `LandingHeavy` | 2.00 s |  | Heavy landing: ground-shaking impact, both legs' struts crashing, shock absorbers venting, debris rattling and the frame creaking as it settles. |
| `ServoWhir` | 2.00 s | yes | Leg actuator motors: harmonic motor whine with gear mesh, brush noise and a little hydraulic flow. Seamless 2 s loop; pitch and level follow leg speed. |
| `StowFold` | 3.70 s |  | Storage (Config.Deployment.StowTime): latches unlocking, actuators folding the legs down with hydraulic release and creaks, transport locks engaging. |

### Combat

| Name | Length | Loop | Description |
| --- | --- | --- | --- |
| `BlasterFire` | 1.00 s |  | Hull cannon discharge: capacitor crack, a low FM plasma thump, electrical sizzle, the gun's recoil mechanism cycling and an open-air slap echo. |
| `BoltImpactArmor` | 1.10 s |  | Bolt striking armour plate: hard metallic clang, plasma splash sizzle and a spray of sparks. |
| `BoltImpactWorld` | 1.20 s |  | Bolt striking ground or rock: sharp crack, heavy thud, a burst of dirt and scattering debris. |
| `LockAchieved` | 0.85 s |  | Target locked: two quick rising chirps resolving into a steady high confirmation tone. |
| `LockAcquiring` | 0.50 s | yes | Target acquisition: a steady radar-style tick pattern. Seamless 0.5 s loop; the controller raises its pitch and rate as the lock builds. |
| `LockLost` | 0.60 s |  | Target lock lost: a falling two-tone with a short burst of static. |
| `ShieldDepleted` | 1.90 s |  | Shield collapse: the hum stuttering, an electrical pop and crackle burst, a falling power-down sweep and a fizzling tail. |
| `ShieldDown` | 1.30 s |  | Shield deactivation: the energy swell falling and closing down to a soft fizzle and click. |
| `ShieldHitZap` | 0.85 s |  | Energy barrier absorbing a hit: glassy inharmonic FM ring, shimmer, a crackling discharge and a soft pressure whump. |
| `ShieldLoop` | 4.00 s | yes | Active shield: a soft beating hum with a faint airy shimmer and the occasional crackle. Seamless 4 s loop; level follows shield energy. |
| `ShieldUp` | 1.70 s |  | Shield activation: a low whump, a rising detuned energy swell opening up, shimmer and a clear bell-like lock-in tone when the barrier stabilises. |
| `WeaponJam` | 0.85 s |  | Weapon malfunction: the breech clunking against a jam, a grinding ratchet and a dull rejection buzz. |
| `WeaponOverheat` | 2.70 s |  | Gun overheat lockout: a two-pulse warning buzz, cooling vents blasting open with a long steam-like hiss, and barrel metal ticking as it cools. |
| `WeaponReady` | 0.70 s |  | Weapon back online: a rising capacitor charge, a breech latch click and a short ready tone. |

### Damage

| Name | Length | Loop | Description |
| --- | --- | --- | --- |
| `AlarmCritical` | 1.00 s | yes | Critical damage alarm: an urgent alternating two-tone. Seamless 1 s loop (cockpit only). |
| `AlarmWarning` | 1.60 s | yes | Warning alarm (overheating): a calmer single tone repeating every 0.8 s. Seamless 1.6 s loop. |
| `ComponentFailure` | 1.70 s |  | A component failing: an electrical blow-out with a hard pop, crunching metal, an arc buzz and a shower of sparks. |
| `ExplosionLarge` | 5.20 s |  | Walker destruction: violent detonation with a ground-shaking boom, roaring fireball, secondary cook-offs, burning crackle, falling steel debris and a long rolling tail. |
| `ExplosionSmall` | 2.60 s |  | Target destruction: a sharp blast, a shorter fireball and scattering debris. |
| `MetalStress` | 2.40 s |  | Damaged structure under load: a deep straining groan, stick-slip creaking of steel joints and a final sharp ping as something gives. |
| `SparksLoop` | 3.00 s | yes | Damaged wiring arcing: irregular bursts of crackling sparks with brief arc buzz over a faint fizz. Seamless 3 s loop. |

### Cockpit

| Name | Length | Loop | Description |
| --- | --- | --- | --- |
| `DisplayBoot` | 1.50 s |  | Cockpit displays powering on: an electrical thunk, a rising high whine, a burst of data chirps and a settling tone. |
| `NotificationPing` | 0.70 s |  | Information notice: a soft two-note bell ping. |
| `NotificationWarning` | 0.60 s |  | Warning notice: two firm mid-pitched alert tones. |
| `ScanPulse` | 2.80 s |  | Area scan: a rising sensor chirp releasing a ping that echoes away into the distance. |
| `SystemFailure` | 0.90 s |  | System failure notice: a descending three-tone error with static. |
| `UiClick` | 0.12 s |  | Cockpit button press: a crisp tactile click with a short electronic blip. |
| `UiConfirm` | 0.50 s |  | System confirmation: two rising clean tones with a light shimmer. |
| `UiDenied` | 0.32 s |  | Control unavailable: two short low buzzes. |
| `UiHover` | 0.09 s |  | Cursor over a control: a very soft, short high tick. |
