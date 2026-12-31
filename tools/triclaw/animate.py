"""Adds the animation set to the built Triclaw.blend.

    python tools/triclaw/animate.py [asset_dir] [preview.glb] [Clip ...]
"""
import os, sys, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
from mathutils import Matrix
import anim
import roblox

ASSETS = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else 'assets/triclaw')
PREVIEW = sys.argv[2] if len(sys.argv) > 2 else None
ONLY = sys.argv[3:] or None

if __name__ == '__main__':
    bpy.ops.wm.open_mainfile(filepath=os.path.join(ASSETS, 'Triclaw.blend'))
    rig, ob = bpy.data.objects['TriclawRig'], bpy.data.objects['Triclaw']
    for a in list(bpy.data.actions):
        bpy.data.actions.remove(a)
    clips, skeleton = anim.add_clips(rig, ob, ONLY)
    for o in bpy.context.selected_objects:
        o.select_set(False)
    ob.select_set(True); rig.select_set(True); bpy.context.view_layer.objects.active = rig
    if PREVIEW:
        bpy.ops.export_scene.gltf(filepath=os.path.abspath(PREVIEW), export_format='GLB', use_selection=True, export_image_format='NONE',
                                  export_animation_mode='ACTIONS', export_optimize_animation_size=True)
        json.dump({k: dict(length=v[1], loop=v[2], markers=v[3], speed=anim.SPEED.get(k, 0)) for k, v in anim.CLIPS.items()},
                  open(os.path.join(os.path.dirname(os.path.abspath(PREVIEW)), 'clips.json'), 'w'), indent=1)
    if not ONLY:
        for b in rig.pose.bones:
            b.matrix_basis = Matrix()
        bpy.context.scene.frame_end = 300
        bpy.ops.wm.save_as_mainfile(filepath=os.path.join(ASSETS, 'Triclaw.blend'), compress=True)
        kit = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'kit')
        roblox.write_animations(os.path.join(kit, 'Animations.rbxmx'), clips, skeleton)
        roblox.write_skeleton(os.path.join(kit, 'Skeleton.luau'), skeleton)
