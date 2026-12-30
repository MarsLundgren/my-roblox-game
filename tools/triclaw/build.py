"""Builds the Triclaw: mesh, 25-bone rig, texture set, FBX for Roblox and a .blend source.

    pip install bpy numpy scipy pillow
    python tools/triclaw/build.py [out_dir] [texture_size] [preview.glb]
"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
import bmesh
from mathutils import Vector, Matrix, Quaternion
import geometry as g
import textures as tx

OUT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else 'assets/triclaw')
SIZE = int(sys.argv[2]) if len(sys.argv) > 2 else 2048
PREVIEW = os.path.abspath(sys.argv[3]) if len(sys.argv) > 3 else None    # optional .glb for the web viewer
NAME = 'Triclaw'


def make_mesh(d):
    me = bpy.data.meshes.new(NAME)
    me.from_pydata(d['V'].tolist(), [], d['F'].tolist())
    uv = me.uv_layers.new(name='UVMap')
    loops = d['F'].reshape(-1)
    uv.uv.foreach_set('vector', d['uv'][loops].astype('f').ravel())
    a = me.attributes.new('third', 'INT', 'FACE'); a.data.foreach_set('value', d['third'].astype('i'))
    ob = bpy.data.objects.new(NAME, me)
    bpy.context.scene.collection.objects.link(ob)
    assert ((d['W'] > 1e-3).sum(1) <= 4).all() and np.allclose(d['W'].sum(1), 1), 'Roblox allows 4 weights per vertex, summing to 1'
    for i, b in enumerate(d['bones']):
        vg = ob.vertex_groups.new(name=b)
        for v in np.nonzero(d['W'][:, i] > 1e-3)[0]:
            vg.add([int(v)], float(d['W'][v, i]), 'REPLACE')
    bm = bmesh.new(); bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-3)
    bmesh.ops.dissolve_degenerate(bm, edges=bm.edges, dist=1e-4)
    # drop faces doubled up by the merge
    seen, dup = set(), []
    for f in bm.faces:
        k = tuple(sorted(v.index for v in f.verts))
        dup.append(f) if k in seen else seen.add(k)
        f.smooth = True
    if dup:
        bmesh.ops.delete(bm, geom=dup, context='FACES')
    bmesh.ops.triangulate(bm, faces=bm.faces)
    bm.to_mesh(me); bm.free()
    return ob


def make_rig(ob):
    arm = bpy.data.armatures.new(NAME + 'Rig')
    rig = bpy.data.objects.new(NAME + 'Rig', arm)
    bpy.context.scene.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode='EDIT')
    for n, (parent, head, tail) in g.skeleton().items():
        b = arm.edit_bones.new(n); b.head, b.tail = head, tail
        if parent:
            b.parent = arm.edit_bones[parent]
        # local X is the hinge axis: rotate about X to bend a leg or open a petal
        h = Vector(head)
        out = Vector((h.x, h.y, 0)) if n.startswith(('Leg', 'Petal')) else Vector((0, 1, 0))
        side = out.normalized().cross(Vector((0, 0, 1)))
        if n.startswith('Petal'):
            side = -side                                    # so positive X opens the petal
        y = (b.tail - b.head).normalized()
        b.align_roll(side.cross(y))
        b.use_deform = n != 'Root'
    bpy.ops.object.mode_set(mode='OBJECT')
    ob.parent = rig
    mod = ob.modifiers.new('Armature', 'ARMATURE'); mod.object = rig
    return rig


def pose(rig, rot, loc=None):
    for b in rig.pose.bones:
        b.rotation_mode = 'QUATERNION'
        b.rotation_quaternion = Quaternion((1, 0, 0), np.radians(rot.get(b.name, 0)))
        b.location = (loc or {}).get(b.name, (0, 0, 0))
    bpy.context.view_layer.update()


def open_pose(k):
    """k = 0 bud, 1 full flower"""
    r = {}
    for n, _ in g.PETALS:
        r[f'Petal_{n}_1'] = 60 * k; r[f'Petal_{n}_2'] = 18 * k; r[f'Petal_{n}_3'] = 10 * k
    return r


def image(name, arr, colorspace='Non-Color', is_float=False):
    a = np.asarray(arr, 'f')
    if a.ndim == 2:
        a = np.repeat(a[..., None], 3, -1)
    a = np.concatenate([a, np.ones(a.shape[:2] + (1,), 'f')], -1)
    im = bpy.data.images.new(name, a.shape[1], a.shape[0], float_buffer=is_float)
    im.colorspace_settings.name = colorspace
    im.pixels.foreach_set(a.ravel())
    return im


def read(im):
    a = np.empty(len(im.pixels), 'f'); im.pixels.foreach_get(a)
    return a.reshape(im.size[1], im.size[0], 4)[..., :3]


def bake(ob, kind, size, samples, height=None):
    """Bake one copy of each chart; the others are parked outside the UV square meanwhile."""
    me = ob.data
    third = np.zeros(len(me.polygons), 'i'); me.attributes['third'].data.foreach_get('value', third)
    ls = np.repeat(third, 3)
    uv = np.empty(len(me.loops) * 2, 'f'); me.uv_layers[0].uv.foreach_get('vector', uv)
    moved = uv.reshape(-1, 2).copy(); moved[:, 0] += ls * 2.0
    me.uv_layers[0].uv.foreach_set('vector', moved.ravel())
    mat = bpy.data.materials.new('bake'); mat.use_nodes = True
    nt = mat.node_tree
    target = bpy.data.images.new('bake_' + kind, size, size, float_buffer=True)
    target.colorspace_settings.name = 'Non-Color'
    tn = nt.nodes.new('ShaderNodeTexImage'); tn.image = target
    if height is not None:
        hn = nt.nodes.new('ShaderNodeTexImage'); hn.image = height; hn.interpolation = 'Cubic'
        bp = nt.nodes.new('ShaderNodeBump'); bp.inputs['Distance'].default_value = 1; bp.inputs['Strength'].default_value = 1
        nt.links.new(hn.outputs[0], bp.inputs['Height'])
        nt.links.new(bp.outputs[0], nt.nodes['Principled BSDF'].inputs['Normal'])
    nt.nodes.active = tn
    me.materials.clear(); me.materials.append(mat)
    for o in bpy.context.selected_objects:
        o.select_set(False)
    ob.select_set(True); bpy.context.view_layer.objects.active = ob
    sc = bpy.context.scene
    sc.cycles.samples = samples
    sc.render.bake.margin = 0; sc.render.bake.use_clear = True
    bpy.ops.object.bake(type=kind)
    out = read(target)
    me.uv_layers[0].uv.foreach_set('vector', uv)
    me.materials.clear()
    return out


def fill(a, valid):
    iy, ix = tx.distance_transform_edt(~valid, return_distances=False, return_indices=True)
    return a[iy, ix]


def final_material(ob, paths, strength=3.0):
    mat = bpy.data.materials.new(NAME); mat.use_nodes = True
    nt = mat.node_tree; bs = nt.nodes['Principled BSDF']
    def tex(p, cs):
        n = nt.nodes.new('ShaderNodeTexImage'); n.image = bpy.data.images.load(p); n.image.colorspace_settings.name = cs
        return n.outputs[0]
    col = tex(paths['Color'], 'sRGB')
    nt.links.new(col, bs.inputs['Base Color'])
    nt.links.new(tex(paths['Roughness'], 'Non-Color'), bs.inputs['Roughness'])
    nt.links.new(tex(paths['Metalness'], 'Non-Color'), bs.inputs['Metallic'])
    nm = nt.nodes.new('ShaderNodeNormalMap'); nt.links.new(tex(paths['Normal'], 'Non-Color'), nm.inputs['Color'])
    nt.links.new(nm.outputs[0], bs.inputs['Normal'])
    mul = nt.nodes.new('ShaderNodeMix'); mul.data_type = 'RGBA'; mul.blend_type = 'MULTIPLY'; mul.inputs[0].default_value = 1
    nt.links.new(col, mul.inputs[6]); nt.links.new(tex(paths['EmissiveMask'], 'Non-Color'), mul.inputs[7])
    nt.links.new(mul.outputs[2], bs.inputs['Emission Color']); bs.inputs['Emission Strength'].default_value = strength
    ob.data.materials.clear(); ob.data.materials.append(mat)
    return mat


def main():
    from PIL import Image
    os.makedirs(OUT, exist_ok=True)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if 'cycles' not in bpy.context.preferences.addons:
        bpy.ops.preferences.addon_enable(module='cycles')
    sc = bpy.context.scene
    sc.render.engine = 'CYCLES'; sc.cycles.device = 'CPU'
    sc.unit_settings.system = 'NONE'
    d = g.assemble()
    ob = make_mesh(d); rig = make_rig(ob)

    maps = tx.paint(d, SIZE)
    valid = maps['valid']
    him = image('height', maps['height'], is_float=True)
    nrm = fill(bake(ob, 'NORMAL', SIZE, 4, him), valid)
    pose(rig, open_pose(.35))                               # occlusion with the bud half open, a fair average
    small = SIZE // 2
    ao = fill(bake(ob, 'AO', small, 96), valid[::2, ::2])
    pose(rig, {})
    ao = tx.gaussian_filter(np.repeat(np.repeat(ao[..., 0], 2, 0), 2, 1), 1.5)
    col, rough, metal, emit = tx.composite(maps, ao)

    paths = {}
    for n, a in (('Color', col), ('Normal', nrm), ('Roughness', rough), ('Metalness', metal), ('EmissiveMask', emit)):
        p = os.path.join(OUT, f'{NAME}_{n}.png'); paths[n] = p
        Image.fromarray((np.clip(a[::-1], 0, 1) * 255 + .5).astype('u1')).save(p, optimize=True)
    final_material(ob, paths)
    ob.data.attributes.remove(ob.data.attributes['third'])

    for o in bpy.context.selected_objects:
        o.select_set(False)
    ob.select_set(True); rig.select_set(True); bpy.context.view_layer.objects.active = rig
    # Roblox reads FBX centimetres, so 0.01 keeps 1 unit = 1 stud
    bpy.ops.export_scene.fbx(filepath=os.path.join(OUT, NAME + '.fbx'), use_selection=True, object_types={'ARMATURE', 'MESH'},
                             global_scale=.01, add_leaf_bones=False, bake_anim=False, use_armature_deform_only=False,
                             mesh_smooth_type='OFF', use_tspace=True, path_mode='COPY', embed_textures=True)
    for im in list(bpy.data.images):
        if im.name.startswith(('bake_', 'height')):
            bpy.data.images.remove(im)
    for m in list(bpy.data.materials):
        if m.name.startswith('bake'):
            bpy.data.materials.remove(m)
    import anim
    anim.add_clips(rig)
    if PREVIEW:
        bpy.ops.export_scene.gltf(filepath=PREVIEW, export_format='GLB', use_selection=True, export_image_format='NONE',
                                  export_animation_mode='ACTIONS', export_tangents=False, export_optimize_animation_size=True)
    for b in rig.pose.bones:
        b.matrix_basis = Matrix()
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, NAME + '.blend'), compress=True, relative_remap=True)
    print('tris', len(ob.data.polygons), 'verts', len(ob.data.vertices), 'bones', len(rig.data.bones), 'size', tuple(round(x, 2) for x in ob.dimensions))


if __name__ == '__main__':
    main()
