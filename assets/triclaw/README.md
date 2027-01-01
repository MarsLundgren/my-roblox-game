# Triclaw

Three-legged alien with a flower head. One skinned mesh, 17,976 triangles, 25 bones,
9.6 studs tall. Faces -Z. Not yet tested in Roblox Studio.

| File | Use |
| --- | --- |
| `Triclaw.rbxm` | **the finished Roblox model**: mesh, bones, textures, glow, all eight animations and the fight script inside |
| `Triclaw.fbx` | the rigged model, with colour, normal, roughness and metalness textures embedded |
| `Triclaw_*.png` | the 2048 px texture set |
| `Triclaw.blend` | Blender source, with one action per animation, 60 fps |
| `TriclawAI.rbxm` | the fight script on its own; drop it inside an installed Triclaw model |
| `TriclawKit.rbxm` | the eight animations as KeyframeSequences, an installer and a small track loader |
| `Triclaw_Showcase.rbxl` | opens on its own: press Play in Studio and pick an animation |

The showcase is for showing people. Its script rebuilds the mesh from stored numbers each time it
runs, so nothing has to be uploaded. Use the FBX and the kit for the real game.

## Using the finished model

Drag `Triclaw.rbxm` into Studio. The animations are KeyframeSequences in its `Animations` folder:
right-click each one, choose **Save to Roblox**, and paste the ids into `TriclawAnimator`.
Until a clip has an id it only plays in Studio.

`TriclawAI` makes it fight as soon as the game runs. The settings (health, damage, speed, ranges,
respawn) are at the top of that script. It wanders near where you placed it, hunts players it can
reach, claws up close, roars and pounces, and jumps on walls. Any weapon that damages a `Humanoid`
works on it; the `Humanoid` and hit parts are in the model's `Hitbox`, created when the game starts.
While its mouth is open in Attack1, any damage kills it at once.

The mesh comes from the uploaded model asset 137021298744567 and the glow from image 90241958885223.

## Importing the FBX yourself instead

1. In Studio choose **Import 3D** and pick `Triclaw.fbx`. If a rig type is offered, choose Custom.
2. Check the size in the importer: about 9.3 x 9.6 x 8 studs. If it is 100 times off, change the scale unit.
3. For the glow, set `EmissiveMaskContent` on the mesh's `SurfaceAppearance` to `Triclaw_EmissiveMask.png`,
   then raise `EmissiveStrength` (start around 3).

4. Drag `TriclawKit.rbxm` into `ServerStorage`.
5. Click the imported model, then run this in the command bar:

   ```lua
   require(game.ServerStorage.TriclawKit.Install)()
   ```

   It fits the animations to the bones Studio created and adds an `AnimationController`,
   `Animator`, the `Animations` folder and two scripts to the model.
6. Press **Run** (F8). The `Preview` script plays every animation in turn. Delete it afterwards.
7. A live game only plays published animations. Right-click each KeyframeSequence in the model's
   `Animations` folder, choose **Save to Roblox**, and paste the ids into `TriclawAnimator`.

## Animations

| Clip | Seconds | Loops | Markers |
| --- | --- | --- | --- |
| Idle | 5.0 | yes | |
| Walk | 1.0 | yes | `FootFrontRight` `FootBack` `FootFrontLeft` |
| Sprint | 0.5 | yes | `FootFrontRight` `FootBack` `FootFrontLeft` |
| Latch | 1.9 | no | `Launch` 0.40, `Impact` 0.84 |
| Attack1 | 3.7 | no | `WeakPointOpen` 0.45, `Roar` 0.50, `Launch` 2.10, `Hit` 2.70, `WeakPointClosed` 2.75 |
| Attack2 | 1.4 | no | `Swing` 0.47, `Hit` 0.60 |
| Attack3 | 1.75 | no | `Swing` 0.59, `Hit` 0.74 |
| Death | 3.6 | no | `Fall` 1.18, `BodyHitGround` 1.43, `Dead` 3.50 |

* All clips play in place. Game code moves the model.
* Feet grip the ground at 6.9 studs/s for Walk and 26.3 studs/s for Sprint. For other speeds use
  `TriclawAnimator.setGroundSpeed`.
* Attack1: move the model to the player between `Launch` and `Hit`. The orange mouth is exposed
  between `WeakPointOpen` and `WeakPointClosed`.
* Latch: between `Launch` and `Impact`, move the model to the wall and turn it so its feet face the
  wall. The clip ends clinging in a pose close to Idle.
* Death freezes on its last pose when `Dead` fires, if loaded through `TriclawAnimator`.

## Bones

`Root > Body > Bulb > Maw`

* `Leg_<FrontLeft|FrontRight|Back>_<Thigh|Shin|Ankle|Claw>`, thighs under `Body`
* `Petal_<Front|BackLeft|BackRight>_<1|2|3>`, hinge to tip, under `Bulb`

`Maw` moves the throat and its teeth: slide it up to thrust the mouth out.

In Blender, local X is the hinge on every leg and petal bone. Positive X opens a petal;
about 60, 18 and 10 degrees on bones 1, 2 and 3 is the full flower.

## Rebuilding

```bash
pip install bpy numpy scipy pillow
python tools/triclaw/build.py       # model and textures
python tools/triclaw/export_fbx.py  # the FBX again, facing the right way for Roblox
python tools/triclaw/animate.py     # animations, about 20 seconds
rojo build tools/triclaw/kit/default.project.json -o assets/triclaw/TriclawKit.rbxm
lune run tools/triclaw/test_kit.luau
rojo build tools/triclaw/fight/default.project.json -o assets/triclaw/TriclawAI.rbxm
lune run tools/triclaw/test_fight.luau  # the fight script in a simulated world
# after uploading the FBX as a Model and downloading what Roblox made of it:
lune run tools/triclaw/assemble.luau uploaded.rbxm 90241958885223 assets/triclaw/Triclaw.rbxm
python tools/triclaw/showcase.py    # also needs: pip install zstandard
rojo build tools/triclaw/showcase/default.project.json -o assets/triclaw/Triclaw_Showcase.rbxl
lune run tools/triclaw/test_showcase.luau
```
