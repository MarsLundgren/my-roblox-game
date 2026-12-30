"""Renders the built .blend. python tools/triclaw/render.py file.blend out.png [open 0..1] [x,y,z camera] [x,y,z target] [px]"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
from mathutils import Vector
argv = sys.argv; sys.argv = argv[:1]
import build
vec = lambda s: tuple(float(x) for x in s.split(','))
blend, out = argv[1], argv[2]
k = float(argv[3]) if len(argv) > 3 else 0
cam_at = vec(argv[4]) if len(argv) > 4 else (4, 24, 6)
look = vec(argv[5]) if len(argv) > 5 else (0, 0, 4.6)
px = int(argv[6]) if len(argv) > 6 else 900
bpy.ops.wm.open_mainfile(filepath=os.path.abspath(blend))
if 'cycles' not in bpy.context.preferences.addons:
    bpy.ops.preferences.addon_enable(module='cycles')
sc = bpy.context.scene; rig = bpy.data.objects['TriclawRig']
build.pose(rig, build.open_pose(k))
w = bpy.data.worlds.new('w'); sc.world = w; w.use_nodes = True
w.node_tree.nodes['Background'].inputs[0].default_value = (.16, .18, .21, 1)
def light(loc, e, size, col):
    l = bpy.data.lights.new('l', 'AREA'); l.energy = e; l.size = size; l.color = col
    o = bpy.data.objects.new('l', l); o.location = loc; sc.collection.objects.link(o)
    o.rotation_euler = (Vector((0, 0, 5)) - Vector(loc)).to_track_quat('-Z', 'Y').to_euler()
light((9, 13, 15), 2300, 4, (1, .95, .88)); light((-13, 7, 8), 900, 3, (.75, .87, 1)); light((3, -14, 12), 1900, 3, (.8, .9, 1))
me = bpy.data.meshes.new('floor'); me.from_pydata([(-60, -60, 0), (60, -60, 0), (60, 60, 0), (-60, 60, 0)], [], [(0, 1, 2, 3)])
fl = bpy.data.objects.new('floor', me); sc.collection.objects.link(fl)
m = bpy.data.materials.new('floor'); m.use_nodes = True
m.node_tree.nodes['Principled BSDF'].inputs['Base Color'].default_value = (.10, .11, .125, 1); me.materials.append(m)
c = bpy.data.cameras.new('c'); c.lens = 62; co = bpy.data.objects.new('c', c); sc.collection.objects.link(co); sc.camera = co
co.location = cam_at; co.rotation_euler = (Vector(look) - Vector(cam_at)).to_track_quat('-Z', 'Y').to_euler()
sc.render.engine = 'CYCLES'; sc.cycles.samples = 40; sc.cycles.use_denoising = True
sc.view_settings.view_transform = 'AgX'; sc.view_settings.look = 'AgX - Medium High Contrast'
sc.render.resolution_x = sc.render.resolution_y = px
sc.render.filepath = os.path.abspath(out); bpy.ops.render.render(write_still=True)
