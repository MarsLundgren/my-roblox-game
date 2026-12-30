# Testing

## Automated checks (run before every commit)

```bash
tools/check/all.sh
```

This runs, in order:

| Check | Command | What it covers |
| --- | --- | --- |
| Build | `rojo build` | the project tree is valid and every file maps to an instance |
| Types | `tools/check/analyze.sh` | strict Luau type checking of all of `src/` (luau-lsp) |
| Unit tests | `tools/test/run.sh [filter]` | pure logic under Lune: state machine, components, shield, heat, engine, XP, customization, settings, target lock, gait and leg IK, rig building, network guards, persistence schema, statistics, UI rules |
| Audio | `python3 tools/audio/verify.py` | every generated sound decodes, has the right length, stays under the peak ceiling, is not silent, does not clip and loops cleanly |

Requirements: Rojo 7, luau-lsp, Lune 0.11, Python 3 with numpy, and ffmpeg.

Lune's Roblox library has no physics, rendering or networking. That means the
controllers and services are type-checked but **not executed** by these
tests. Everything below has to be checked in Studio.

## In-Studio checklist

Open the built place, enable API access for DataStores, and press **Play**
(or start a local server with 2 players for the multiplayer items). The test
range is built automatically. Tick each item only after you have seen it work.

### Cockpit
- [ ] Board a walker (F at the walker). The cockpit view puts the eye point behind the console. All four displays face the pilot and can be read.
- [ ] Displays stay dark in standby. They light at "DISPLAYS ONLINE" during startup and go dark at "DISPLAYS POWERING DOWN".
- [ ] Each cockpit button (B frees the cursor) does what its key does. Unavailable buttons show their reason on hover.
- [ ] The pilot ID card shows the real designation, pilot name and status.

### Movement
- [ ] Engine start (E) runs every stage, the walker rises, and it becomes operational.
- [ ] Walk, Standard and Fast (Shift): the feet stay planted with no sliding, and mode changes blend.
- [ ] Turning on the spot, reversing, slopes, steps, ledges and water all keep the feet on the ground.
- [ ] Crouch (C) lowers the hull and slows movement. Jump (Space): squat, launch, tuck, landing compression. A hard landing damages the legs.

### Combat
- [ ] Contacts appear in range. Holding right mouse goes through the stages Detected, Acquiring, Locking, Locked. Tab switches target.
- [ ] Firing produces a bolt from the muzzle and an impact. Damage reaches training targets, and destroyed targets explode (visual only).
- [ ] Heat rises and causes overheat lockout and recovery. Weapons are safe in Recon and Maintenance modes.

### Defence
- [ ] Shield (F while piloting) shows the bubble, absorbs hits with a flare, depletes and recovers.

### Damage
- [ ] Each component's damage has its listed effect (limp, slower lock, display interference, weapon offline, and so on).
- [ ] Critical temperature causes an emergency shutdown with a restart lockout. Destruction collapses the walker and removes the wreck later.
- [ ] Repair works at a maintenance bay in Maintenance mode with the engine off.

### Engine
- [ ] Shutdown sequence, cooling sound, and restart lockout after an emergency.

### Persistence
- [ ] Statistics, XP, customization and settings survive leaving and rejoining. The terminal shows DATA ONLINE.

### Multiplayer
- [ ] A second player's walker animates smoothly, can be targeted and damaged, and its sounds play positionally.
- [ ] Exploit attempts are refused: firing while not the pilot, too-fast movement (movement guard), out-of-range locks.
