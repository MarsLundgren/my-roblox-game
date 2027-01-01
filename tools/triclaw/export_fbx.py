"""Exports Triclaw.fbx from Triclaw.blend, turned so that Roblox's importer has it facing -Z.

    python tools/triclaw/export_fbx.py [out.fbx]
"""
import math, os, sys
import bpy
from mathutils import Matrix

ASSETS = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'assets', 'triclaw')


def export(path):
    rig, ob = bpy.data.objects['TriclawRig'], bpy.data.objects['Triclaw']
    if rig.animation_data:
        rig.animation_data.action = None
    for b in rig.pose.bones:
        b.matrix_basis = Matrix()
    turn = Matrix.Rotation(math.pi, 4, 'Z')
    ob.data.transform(turn); rig.data.transform(turn)       # baked in, so no object carries a rotation
    for o in bpy.context.selected_objects:
        o.select_set(False)
    ob.select_set(True); rig.select_set(True); bpy.context.view_layer.objects.active = rig
    bpy.ops.export_scene.fbx(filepath=path, use_selection=True, object_types={'ARMATURE', 'MESH'},
                             global_scale=.01, add_leaf_bones=False, bake_anim=False, use_armature_deform_only=False,
                             mesh_smooth_type='OFF', use_tspace=True, path_mode='COPY', embed_textures=True)   # Roblox reads centimetres


if __name__ == '__main__':
    bpy.ops.wm.open_mainfile(filepath=os.path.join(ASSETS, 'Triclaw.blend'))
    export(os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ASSETS, 'Triclaw.fbx'))
