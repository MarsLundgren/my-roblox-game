import sys, json, math
import bpy
from mathutils import Vector
fbx, manifest_path, out_png = sys.argv[1], sys.argv[2], sys.argv[3]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=fbx)
man = json.load(open(manifest_path))
objs = {o.name: o for o in bpy.data.objects if o.type == 'MESH'}
print('imported meshes:', len(objs))
# Compare each piece's world bounding box (Blender Z-up meters) with manifest (Y-up studs, scale 1 unit=1 stud)
worst = 0
for p in man['pieces']:
    o = objs.get(p['name'])
    if o is None:
        print('MISSING', p['name']); continue
    pts = [o.matrix_world @ Vector(c) for c in o.bound_box]
    # Blender import converts FBX Y-up to Z-up: blender (x, y, z) = fbx (x, -z, y)
    xs = [q.x for q in pts]; ys = [q.y for q in pts]; zs = [q.z for q in pts]
    lo = (min(xs), min(zs), -max(ys)); hi = (max(xs), max(zs), -min(ys))
    c = [(a + b) / 2 for a, b in zip(lo, hi)]
    err = max(abs(c[i] - p['center'][i]) for i in range(3))
    worst = max(worst, err)
print('max piece-center error vs manifest (studs):', round(worst, 4))
# Pose test: rotate the left leg chain around manifest pivots to prove the pivots are right.
def rot_about(o, pivot_studs, angle_deg):
    pv = Vector((pivot_studs[0], -pivot_studs[2], pivot_studs[1]))
    R = __import__('mathutils').Matrix.Rotation(math.radians(angle_deg), 4, 'X')
    T = __import__('mathutils').Matrix.Translation(pv)
    o.matrix_world = T @ R @ T.inverted() @ o.matrix_world
segs = man['segments']
chain = {'LeftThigh': -25, 'LeftCalf': 35, 'LeftShin': -20, 'LeftFoot': 10}
# apply cumulative rotations parent->child
order = ['LeftThigh', 'LeftCalf', 'LeftShin', 'LeftFoot']
for i, sname in enumerate(order):
    ang = chain[sname]
    affected = order[i:]
    for p in man['pieces']:
        if p['segment'] in affected:
            rot_about(objs[p['name']], segs[sname]['pivot'], ang)
    if sname == 'LeftThigh':
        for p in man['pieces']:
            if p['segment'] == 'LeftPistonLower':
                rot_about(objs[p['name']], segs[sname]['pivot'], ang)
# camera + light, render from the left side
scene = bpy.context.scene
cam = bpy.data.cameras.new('cam'); cam.type = 'ORTHO'; cam.ortho_scale = 22
co = bpy.data.objects.new('cam', cam); scene.collection.objects.link(co)
co.location = (-40, -2, 9); co.rotation_euler = (math.radians(90), 0, math.radians(-90))
scene.camera = co
sun = bpy.data.lights.new('sun', 'SUN'); sun.energy = 3
so = bpy.data.objects.new('sun', sun); scene.collection.objects.link(so); so.rotation_euler = (math.radians(50), 0, math.radians(-60))
world = bpy.data.worlds.new('w'); world.color = (0.05, 0.05, 0.07); scene.world = world
scene.render.engine = 'CYCLES'
scene.cycles.device = 'CPU'
scene.cycles.samples = 8
import random
random.seed(3)
for o in bpy.data.objects:
    if o.type == 'MESH':
        m = bpy.data.materials.new(o.name + '_dbg')
        m.diffuse_color = (random.random(), random.random(), random.random(), 1)
        m.use_nodes = True
        bsdf = m.node_tree.nodes.get('Principled BSDF')
        if bsdf: bsdf.inputs['Base Color'].default_value = m.diffuse_color
        o.data.materials.clear(); o.data.materials.append(m)
scene.render.resolution_x = 900; scene.render.resolution_y = 900
scene.render.filepath = out_png
bpy.ops.render.render(write_still=True)
print('rendered', out_png)
