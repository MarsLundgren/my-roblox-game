"""Packs the finished alien into data files for the self-contained showcase place.

    python tools/triclaw/showcase.py
    rojo build tools/triclaw/showcase/default.project.json -o assets/triclaw/Triclaw_Showcase.rbxl

A Roblox file cannot hold a mesh, only a link to an uploaded one. The showcase stores the
vertices, textures and animation as text instead, and its script rebuilds them on Play.
"""
import base64, json, os, struct, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bpy
import numpy as np
import zstandard
from PIL import Image
import anim
from roblox import TO_RBX

HERE = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.join(HERE, '..', '..', 'assets', 'triclaw')
OUT = os.path.join(HERE, 'showcase', 'Data')
CHUNK = 190_000                                             # a StringValue holds at most 200,000 characters
TYPES = {5121: ('u1', 1), 5123: ('<u2', 2), 5125: ('<u4', 4), 5126: ('<f4', 4)}


def read_glb(path):
    b = open(path, 'rb').read(); n = struct.unpack('<I', b[12:16])[0]
    j = json.loads(b[20:20 + n]); body = b[28 + n:]

    def get(i):
        a = j['accessors'][i]; v = j['bufferViews'][a['bufferView']]; t, size = TYPES[a['componentType']]
        w = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[a['type']]
        o = v.get('byteOffset', 0) + a.get('byteOffset', 0)
        return np.frombuffer(body, t, a['count'] * w, o).reshape(a['count'], w)
    prim = j['meshes'][0]['primitives'][0]; at = prim['attributes']
    names = [j['nodes'][i]['name'] for i in j['skins'][0]['joints']]
    return names, *(get(at[k]) for k in ('POSITION', 'NORMAL', 'TEXCOORD_0', 'JOINTS_0', 'WEIGHTS_0')), get(prim['indices']).reshape(-1, 3)


def pack(name, raw):
    text = base64.b64encode(zstandard.ZstdCompressor(level=19, write_content_size=True).compress(raw)).decode()
    parts = [text[i:i + CHUNK] for i in range(0, len(text), CHUNK)]
    for i, p in enumerate(parts, 1):
        open(os.path.join(OUT, f'{name}_{i}.txt'), 'w').write(p)
    print(f'{name}: {len(raw)} bytes -> {len(text)} characters in {len(parts)} parts')
    return len(parts)


def texture(name, size, channels):
    im = Image.open(os.path.join(ASSETS, f'Triclaw_{name}.png')).convert('RGB' if channels == 3 else 'L').resize((size, size), Image.LANCZOS)
    a = np.asarray(im).reshape(size * size, channels).T     # one plane per channel, stored as differences
    return np.diff(a.astype(np.int16), axis=1, prepend=0).astype(np.uint8).tobytes()


def quat(m):
    """xyzw quaternions of (n,3,3) rotations, neighbours on the same side."""
    from mathutils import Matrix
    q = np.array([(lambda k: (k.x, k.y, k.z, k.w))(Matrix(x.tolist()).to_quaternion()) for x in m])
    for i in range(1, len(q)):
        if q[i] @ q[i - 1] < 0:
            q[i] = -q[i]
    return q


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        os.remove(os.path.join(OUT, f))
    bpy.ops.wm.open_mainfile(filepath=os.path.join(ASSETS, 'Triclaw.blend'))
    rig_ob, ob = bpy.data.objects['TriclawRig'], bpy.data.objects['Triclaw']
    rig_ob.animation_data.action = None
    for o in bpy.context.selected_objects:
        o.select_set(False)
    ob.select_set(True); rig_ob.select_set(True)
    glb = os.path.join(tempfile.mkdtemp(), 'm.glb')
    bpy.ops.export_scene.gltf(filepath=glb, export_format='GLB', use_selection=True, export_image_format='NONE', export_animations=False)
    names, P, N, UV, J, W, F = read_glb(glb)
    rig, mesh = anim.from_blender(rig_ob, ob)
    order = np.argsort(-W, 1)[:, :2]
    j = np.take_along_axis(J, order, 1); w = np.take_along_axis(W, order, 1)
    assert (w.sum(1) > .999).all(), 'more than two bones on a vertex'
    w = w / w.sum(1, keepdims=True)
    j[w[:, 1] < 1e-4, 1] = j[w[:, 1] < 1e-4, 0]
    index = np.array([rig.order.index(n) for n in names], 'u1')

    clips, info, lo, hi = [], {}, np.full(3, 1e9), np.full(3, -1e9)
    for name, (_, length, loop, markers, _) in anim.CLIPS.items():
        basis, _ = anim.bake(rig, name, mesh); n = len(basis['Body'])
        v = anim.skin(rig, basis, n, mesh, slice(None)).reshape(-1, 3)
        lo = np.minimum(lo, v.min(0)); hi = np.maximum(hi, v.max(0))
        a = np.zeros((n, len(rig.order), 7), '<f4'); a[:, :, 6] = 1
        for k, b in enumerate(rig.order):
            if b in basis:
                a[:, k, :3] = basis[b][:, :3, 3]; a[:, k, 3:] = quat(basis[b][:, :3, :3])
        info[name] = dict(first=sum(len(c) for c in clips), frames=n, length=length, loop=loop, markers=markers, speed=anim.SPEED.get(name, 0))
        clips.append(a)
    # the mesh sits in a fixed box that every pose fits in, so its centre and size never change
    lo, hi = np.array([lo[0], lo[2], -hi[1]]), np.array([hi[0], hi[2], -lo[1]])
    centre = np.round((lo + hi) / 2, 1); half = np.ceil((hi - lo) / 2 + .5)
    rest = {b: TO_RBX @ rig.rest[b] for b in rig.order}
    bones = [dict(name=b, parent=rig.order.index(rig.parent[b]) + 1 if rig.parent[b] else 0,
                  rest=[*rest[b][:3, 3].tolist(), *rest[b][:3, :3].ravel().tolist()]) for b in rig.order]
    meta = dict(verts=len(P), tris=len(F), fps=anim.FPS, bones=bones, clips=info, centre=centre.tolist(), half=half.tolist(), parts={},
                textures=dict(Color=[1024, 3], Normal=[1024, 3], Roughness=[512, 1], Metalness=[512, 1], EmissiveMask=[512, 1]))
    raw = b''.join([P.astype('<f4').tobytes(), N.astype('<f4').tobytes(), UV.astype('<f4').tobytes(),
                    w[:, 0].astype('<f4').tobytes(), (index[j] + 1).astype('u1').tobytes(), F.astype('<u2').tobytes()])
    meta['parts']['Mesh'] = pack('Mesh', raw)
    meta['parts']['Clips'] = pack('Clips', np.concatenate(clips).tobytes())
    for t, (size, ch) in meta['textures'].items():
        meta['parts'][t] = pack(t, texture(t, size, ch))
    json.dump(meta, open(os.path.join(OUT, 'Meta.txt'), 'w'))
    print('box centre', centre, 'half', half)
