# Installing the walker simulator

This project is a [Rojo](https://rojo.space) project. Rojo syncs all of the code
into a place. Two kinds of asset cannot come in through Rojo, because Roblox
only accepts them through Studio or Open Cloud uploads:

* the walker meshes (`assets/models/WalkerRig.fbx`), and
* the sound effects (`assets/audio/*.ogg`).

Each one has a step below. The game still runs without them. Without the meshes
the walker is built from proxy blocks. Without the sounds it is silent and
prints one warning. So you can test the place before doing either step.

## 1. Build or sync the place

Requirements: Roblox Studio and Rojo 7.x. `rojo.exe` is in the repository root
for Windows, or install Rojo with Rokit/Aftman. You also need the Rojo Studio
plugin if you want live sync.

```bash
# one-off build
rojo build -o walker.rbxlx
# or live sync into an open place
rojo serve
```

This creates:

| Instance | Source |
| --- | --- |
| `ReplicatedStorage.Walker` | `src/shared` (config, state machine, simulation models, rig builder, UI theme, sound library) |
| `ReplicatedStorage.WalkerAssets` | empty folder; you put the imported meshes here (step 2) |
| `ServerScriptService.WalkerServer` | `src/server` |
| `StarterPlayer.StarterPlayerScripts.WalkerClient` | `src/client` |

`WalkerAssets` is synced with `$ignoreUnknownInstances`, so Rojo leaves the
meshes you import into it alone.

## 2. Import the walker meshes

`assets/models/WalkerRig.fbx` is the AT-RT model you supplied, split into
19 named pieces. Each piece belongs to one of 16 moving segments: hull, seat,
pelvis, gun, and for each leg the thigh, calf, shin, foot and two piston
halves. The pieces were produced by `tools/rig/export_rig.py`. Their joint
pivots are in `assets/models/rig_manifest.json` and `src/shared/Rig/RigManifest.luau`.

1. In Studio, open the **Home** or **Model** tab and choose **Import 3D**.
   Select `assets/models/WalkerRig.fbx`.
2. Importer settings:
   * **Merge Meshes: off.** Each piece must stay a separate MeshPart.
   * **Import Only As Model: on.**
   * **Anchored**: either value works. The rig builder re-parents and welds
     every piece.
   * Leave the scale and axis settings at their defaults.
3. Rename the imported model to **`WalkerMeshes`** and move it into
   **`ReplicatedStorage.WalkerAssets`**. It must be in ReplicatedStorage,
   because clients use the same meshes for the customization preview.
4. Optional, for performance: select all MeshParts inside `WalkerMeshes` and set
   **CollisionFidelity = Box** and **RenderFidelity = Automatic**. The pieces
   never collide; the walker's only collider is the invisible `Root` box.
5. Press Play. The server log prints one line per walker build. If it says
   `using proxy meshes`, the model was not found; check its name and location.

### Orientation check

The rig builder places every piece from the manifest and sets
`MeshPart.Size` from the manifest bounds, so the importer's position and scale
do not matter. Rotation does matter. If the importer rotated the geometry,
the builder warns:

```
[Walker] WalkerMeshes piece <name> size ... does not match the manifest ...
```

In that case, set `Config.Rig.ImportRotation` in `src/shared/Config.luau` to the
rotation that undoes the importer's rotation. A common case is a Z-up source
that comes in lying on its back:
`CFrame.Angles(math.rad(-90), 0, 0)`. Press Play again; the warning disappears
once the sizes match within `Config.Rig.SizeTolerance`.

### Textures

The source FBX references textures that were not included with the upload.
The pieces are therefore painted by the customization system. Each piece has a
`Paint` attribute (Primary / Secondary / Accent / Light), and the colours come
from the selected preset. If you have the original texture images, upload
them as Images and add `SurfaceAppearance` objects to the MeshParts inside
`WalkerMeshes`. The builder clones whatever you put there.

## 3. Sounds

All sounds are original and synthesised by `tools/audio/generate.py` (numpy
only). The generated `.ogg` files are committed in `assets/audio/`. Roblox
only plays audio that has been uploaded as an asset, so the sounds have to be
uploaded once. See `docs/AUDIO.md` for the full list and the design notes.

### Option A: Open Cloud upload (writes the ids automatically)

1. Create an API key at <https://create.roblox.com/dashboard/credentials>
   with the **Assets API** permissions `asset:read` and `asset:write`. Add
   your user (or group) as the allowed creator.
2. Run the upload. The key is read from the `ROBLOX_API_KEY` environment
   variable, or from `tools/audio/.roblox_api_key`, which is git-ignored:

   ```bash
   export ROBLOX_API_KEY=...            # never commit this
   python3 tools/audio/upload.py --creator-user-id <your user id>
   # or --creator-group-id <group id>
   ```

3. The script writes `src/shared/Audio/SoundIds.luau`. Re-sync or rebuild the
   place. Uploaded audio goes through moderation before it plays; until then
   Studio logs a load failure for that sound.

### Option B: manual upload in Studio

Use the **Asset Manager → Bulk Import** to upload `assets/audio/*.ogg`.
Then copy each asset id into `src/shared/Audio/SoundIds.luau`, using the
same key as the file name without `.ogg`.

### Regenerating the sounds

```bash
pip install numpy          # ffmpeg with libvorbis must be on PATH
python3 tools/audio/generate.py      # writes assets/audio/*.ogg (deterministic)
python3 tools/audio/verify.py        # checks levels, lengths, clipping, loop seams
```

## 4. Data stores (pilot profiles)

Statistics, experience, customization and settings are saved with DataStores.

* In a published place they work automatically.
* In Studio, turn on **Game Settings → Security → Enable Studio Access to API
  Services**, otherwise profiles stay in memory only. The Statistics and Settings
  tab of the pilot terminal (M) shows `DATA OFFLINE` in that case.

## 5. Administrators

Only administrators can change a walker's designation or classification.
The experience owner (user or group owner) is always an administrator. You can
add more in `Config.Admin`:

```lua
Config.Admin = {
	UserIds = { 12345678 },   -- extra admins
	GroupId = 0, MinRank = 254 -- or: everyone at/above this rank in a group
}
```

## 6. The demonstration range

When `Config.TestRange.Enabled` is true, the server builds a small range at
`Config.TestRange.Origin` on first start. It contains deployment pads, a slope,
steps, water, rough ground and training targets. Use it to try every system
without a hand-built map. Set `Enabled = false` once you place deployment pads
in your own map (see `docs/ARCHITECTURE.md`, Deployment).

## 7. Controls (default)

| Action | Key |
| --- | --- |
| Move / turn | W S / A D |
| Movement mode | Left Shift (cycles Walk → Standard → Fast) |
| Jump | Space |
| Crouch | C |
| Fire | Left mouse |
| Target lock | Right mouse (hold) |
| Switch target | Tab |
| Shield | F |
| Engine start / stop | E |
| Camera (cockpit / third person) | V |
| Scan | Q |
| Diagnostics | G |
| Menu | M |
| Free cursor for cockpit buttons | B |
| Exit walker (standby only) | X |

Bindings live in `Config.Controls`.
