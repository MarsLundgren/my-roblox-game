# Triclaw

Three-legged alien with a flower head. One skinned mesh, 17,976 triangles, 25 bones,
9.6 studs tall. Faces -Z. Not yet tested in Roblox Studio.

| File | Use |
| --- | --- |
| `Triclaw.fbx` | the rigged model, with colour, normal, roughness and metalness textures embedded |
| `Triclaw_*.png` | the 2048 px texture set |
| `Triclaw.blend` | Blender source, with the demo actions `Idle`, `Walk` and `Bloom` |

## Importing

1. In Studio choose **Import 3D** and pick `Triclaw.fbx`. If a rig type is offered, choose Custom.
2. Check the size in the importer: about 9.3 x 9.6 x 8 studs. If it is 100 times off, change the scale unit.
3. For the glow, set `EmissiveMaskContent` on the mesh's `SurfaceAppearance` to `Triclaw_EmissiveMask.png`,
   then raise `EmissiveStrength` (start around 3).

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
python tools/triclaw/build.py
```
