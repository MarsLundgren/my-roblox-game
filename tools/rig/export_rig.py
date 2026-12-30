"""Split the single static AT-RT mesh into rig pieces.

Outputs
  assets/models/WalkerRig.fbx            one FBX node per (segment, material)
  assets/models/rig_manifest.json        pivots, piece bounds, anchors (studs)
  src/shared/Rig/RigManifest.luau        the same data as a Luau module

Usage (from the repo root):
  python3 -I tools/rig/export_rig.py [--scale 1.0]

Model space of the manifest (Roblox studs, Roblox axes):
  origin  = on the ground, under the midpoint of the two hip pins
  -Z      = forward (gun and toes), +X = pilot's right, +Y = up
The FBX keeps the source file's units and materials; every node is placed at
its joint pivot so each piece can be inspected in a DCC tool. The Roblox
assembler never relies on importer placement: it positions and sizes every
MeshPart from the manifest.
"""
import argparse
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fbxparse  # noqa: E402
import fbxwrite  # noqa: E402
import segment as S  # noqa: E402

ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
SRC_FBX = os.path.join(ROOT, 'assets', 'source', 'AT-RT.fbx')
OUT_FBX = os.path.join(ROOT, 'assets', 'models', 'WalkerRig.fbx')
OUT_JSON = os.path.join(ROOT, 'assets', 'models', 'rig_manifest.json')
OUT_LUAU = os.path.join(ROOT, 'src', 'shared', 'Rig', 'RigManifest.luau')

ORIGIN = np.array([S.CX, 0.0, S.J['hip'][1]])

# Segment hierarchy: name -> (parent, pivot in source space, damage component, paint channel)
def _leg(side):
    sx = S.CX + (-S.LEG_X_OFFSET if side == 'Left' else S.LEG_X_OFFSET)
    px = S.CX + (-S.PISTON_X_OFFSET if side == 'Left' else S.PISTON_X_OFFSET)
    comp = side + 'Leg'
    return {
        side + 'Thigh': ('Hull', (sx, *S.J['hip']), comp, 'Secondary'),
        side + 'Calf': (side + 'Thigh', (sx, *S.J['knee']), comp, 'Secondary'),
        side + 'Shin': (side + 'Calf', (sx, *S.J['hock']), comp, 'Secondary'),
        side + 'Foot': (side + 'Shin', (sx, *S.J['ankle']), comp, 'Secondary'),
        side + 'PistonUpper': ('Hull', (px, *S.PISTON_TOP), comp, 'Accent'),
        side + 'PistonLower': (side + 'Thigh', (px, *S.PISTON_BOTTOM), comp, 'Accent'),
    }


SEGMENTS = {
    'Hull': (None, (S.CX, *S.J['hip']), 'Body', 'Primary'),
    'Seat': ('Hull', (S.CX, *S.J['hip']), 'Cockpit', 'Secondary'),
    'Pelvis': ('Hull', (S.CX, *S.J['hip']), 'Engine', 'Secondary'),
    'Gun': ('Hull', (S.CX, *S.GUN_PIVOT), 'Weapon', 'Accent'),
}
SEGMENTS.update(_leg('Left'))
SEGMENTS.update(_leg('Right'))


def to_studs(p, scale):
    return (np.asarray(p, dtype=np.float64) - ORIGIN) * scale


def build(scale):
    nodes = fbxparse.parse(SRC_FBX)
    top, g, V, idx, mat = S.mesh_arrays(nodes)
    tri_root = S.components(V, idx)
    seg = S.classify(V, idx, mat, tri_root)

    unknown = set(seg.tolist()) - set(SEGMENTS)
    if unknown:
        raise SystemExit('unmapped segments: %s' % sorted(unknown))

    layer = {name: c for name, c in g.items() if name.startswith('LayerElement')}
    def arr(layer_name, child):
        node = [x for x in layer[layer_name]['children'] if x['name'] == child][0]
        return np.array(fbxparse.val(node['props'][0]))

    normals = arr('LayerElementNormal', 'Normals').reshape(-1, 3)
    nidx = arr('LayerElementNormal', 'NormalsIndex')
    uv = arr('LayerElementUV', 'UV').reshape(-1, 2)
    uvidx = arr('LayerElementUV', 'UVIndex')

    objects = top['Objects']['children']
    mat_nodes = [o for o in objects if o['name'] == 'Material']
    mat_by_name = {}
    for mn in mat_nodes:
        label = mn['props'][1].split('\x00')[0]
        short = label.split('Mtl')[0]
        mat_by_name[short] = mn
    keep_objects = [o for o in objects if o['name'] in ('Material', 'Texture', 'Video')]
    keep_ids = {o['props'][0] for o in keep_objects}
    keep_conns = [c for c in top['Connections']['children'] if c['props'][1] in keep_ids and c['props'][2] in keep_ids]

    next_id = [10_000_000_000]

    def new_id():
        next_id[0] += 1
        return next_id[0]

    model_nodes, geo_nodes, conns, pieces = [], [], [], []
    for seg_name in SEGMENTS:
        pivot = np.array(SEGMENTS[seg_name][1])
        for mi, mname in enumerate(S.MATERIALS):
            tris = np.where((seg == seg_name) & (mat == mi))[0]
            if len(tris) == 0:
                continue
            piece_name = '%s_%s' % (seg_name, mname)
            vids, inv = np.unique(idx[tris].ravel(), return_inverse=True)
            local = V[vids] - pivot
            tri_local = inv.reshape(-1, 3)
            pvi = tri_local.copy()
            pvi[:, 2] = ~pvi[:, 2]
            pv = (tris[:, None] * 3 + np.arange(3)[None, :]).ravel()
            n_used, n_inv = np.unique(nidx[pv], return_inverse=True)
            uv_used, uv_inv = np.unique(uvidx[pv], return_inverse=True)

            gid, mid = new_id(), new_id()
            geo_nodes.append({'name': 'Geometry', 'props': [gid, piece_name + '\x00\x01Geometry', 'Mesh'], 'children': [
                {'name': 'Properties70', 'props': [], 'children': []},
                {'name': 'GeometryVersion', 'props': [('I32', 124)], 'children': []},
                {'name': 'Vertices', 'props': [('arr_d', local.ravel().tolist())], 'children': []},
                {'name': 'PolygonVertexIndex', 'props': [('arr_i', pvi.ravel().tolist())], 'children': []},
                {'name': 'LayerElementNormal', 'props': [('I32', 0)], 'children': [
                    {'name': 'Version', 'props': [('I32', 101)], 'children': []},
                    {'name': 'Name', 'props': [''], 'children': []},
                    {'name': 'MappingInformationType', 'props': ['ByPolygonVertex'], 'children': []},
                    {'name': 'ReferenceInformationType', 'props': ['IndexToDirect'], 'children': []},
                    {'name': 'Normals', 'props': [('arr_d', normals[n_used].ravel().tolist())], 'children': []},
                    {'name': 'NormalsIndex', 'props': [('arr_i', n_inv.tolist())], 'children': []},
                ]},
                {'name': 'LayerElementUV', 'props': [('I32', 0)], 'children': [
                    {'name': 'Version', 'props': [('I32', 101)], 'children': []},
                    {'name': 'Name', 'props': ['UVMap'], 'children': []},
                    {'name': 'MappingInformationType', 'props': ['ByPolygonVertex'], 'children': []},
                    {'name': 'ReferenceInformationType', 'props': ['IndexToDirect'], 'children': []},
                    {'name': 'UV', 'props': [('arr_d', uv[uv_used].ravel().tolist())], 'children': []},
                    {'name': 'UVIndex', 'props': [('arr_i', uv_inv.tolist())], 'children': []},
                ]},
                {'name': 'LayerElementMaterial', 'props': [('I32', 0)], 'children': [
                    {'name': 'Version', 'props': [('I32', 101)], 'children': []},
                    {'name': 'Name', 'props': [''], 'children': []},
                    {'name': 'MappingInformationType', 'props': ['AllSame'], 'children': []},
                    {'name': 'ReferenceInformationType', 'props': ['IndexToDirect'], 'children': []},
                    {'name': 'Materials', 'props': [('arr_i', [0])], 'children': []},
                ]},
                {'name': 'Layer', 'props': [('I32', 0)], 'children': [
                    {'name': 'Version', 'props': [('I32', 100)], 'children': []},
                    {'name': 'LayerElement', 'props': [], 'children': [
                        {'name': 'Type', 'props': ['LayerElementNormal'], 'children': []},
                        {'name': 'TypedIndex', 'props': [('I32', 0)], 'children': []}]},
                    {'name': 'LayerElement', 'props': [], 'children': [
                        {'name': 'Type', 'props': ['LayerElementUV'], 'children': []},
                        {'name': 'TypedIndex', 'props': [('I32', 0)], 'children': []}]},
                    {'name': 'LayerElement', 'props': [], 'children': [
                        {'name': 'Type', 'props': ['LayerElementMaterial'], 'children': []},
                        {'name': 'TypedIndex', 'props': [('I32', 0)], 'children': []}]},
                ]},
            ]})
            t_cm = (pivot - ORIGIN) * 100.0
            model_nodes.append({'name': 'Model', 'props': [mid, piece_name + '\x00\x01Model', 'Mesh'], 'children': [
                {'name': 'Version', 'props': [('I32', 232)], 'children': []},
                {'name': 'Properties70', 'props': [], 'children': [
                    {'name': 'P', 'props': ['Lcl Translation', 'Lcl Translation', '', 'A', float(t_cm[0]), float(t_cm[1]), float(t_cm[2])], 'children': []},
                    {'name': 'P', 'props': ['Lcl Rotation', 'Lcl Rotation', '', 'A', 0.0, 0.0, 0.0], 'children': []},
                    {'name': 'P', 'props': ['Lcl Scaling', 'Lcl Scaling', '', 'A', 100.0, 100.0, 100.0], 'children': []},
                    {'name': 'P', 'props': ['DefaultAttributeIndex', 'int', 'Integer', '', ('I32', 0)], 'children': []},
                    {'name': 'P', 'props': ['InheritType', 'enum', '', '', ('I32', 1)], 'children': []},
                ]},
                {'name': 'MultiLayer', 'props': [('I32', 0)], 'children': []},
                {'name': 'MultiTake', 'props': [('I32', 0)], 'children': []},
                {'name': 'Shading', 'props': [True], 'children': []},
                {'name': 'Culling', 'props': ['CullingOff'], 'children': []},
            ]})
            conns.append({'name': 'C', 'props': ['OO', mid, 0], 'children': []})
            conns.append({'name': 'C', 'props': ['OO', gid, mid], 'children': []})
            conns.append({'name': 'C', 'props': ['OO', mat_by_name[mname]['props'][0], mid], 'children': []})

            world = V[vids]
            lo, hi = to_studs(world.min(0), scale), to_studs(world.max(0), scale)
            pieces.append({
                'name': piece_name,
                'segment': seg_name,
                'material': mname,
                'triangles': int(len(tris)),
                'center': ((lo + hi) / 2).round(4).tolist(),
                'size': (hi - lo).round(4).tolist(),
            })

    # Definitions with corrected counts (drop camera/light node attributes)
    defs = top['Definitions']
    new_defs = {'name': 'Definitions', 'props': [], 'children': []}
    counts = {'GlobalSettings': 1, 'Geometry': len(geo_nodes), 'Model': len(model_nodes),
              'Material': sum(1 for o in keep_objects if o['name'] == 'Material'),
              'Texture': sum(1 for o in keep_objects if o['name'] == 'Texture'),
              'Video': sum(1 for o in keep_objects if o['name'] == 'Video')}
    new_defs['children'].append({'name': 'Version', 'props': [('I32', 100)], 'children': []})
    new_defs['children'].append({'name': 'Count', 'props': [('I32', sum(counts.values()))], 'children': []})
    for ot in defs['children']:
        if ot['name'] != 'ObjectType':
            continue
        tname = ot['props'][0]
        if tname not in counts:
            continue
        ch = [c for c in ot['children'] if c['name'] != 'Count']
        new_defs['children'].append({'name': 'ObjectType', 'props': [tname], 'children': [
            {'name': 'Count', 'props': [('I32', counts[tname])], 'children': []}] + ch})

    def fix_types(n):
        """Re-tag parsed scalars so ints that were I32 stay I32 when written."""
        props = []
        for p in n['props']:
            props.append(p)
        return {'name': n['name'], 'props': props, 'children': [fix_types(c) for c in n['children']]}

    out_nodes = []
    for n in nodes:
        if n['name'] == 'Definitions':
            out_nodes.append(new_defs)
        elif n['name'] == 'Objects':
            out_nodes.append({'name': 'Objects', 'props': [], 'children': geo_nodes + model_nodes + [fix_types(o) for o in keep_objects]})
        elif n['name'] == 'Connections':
            out_nodes.append({'name': 'Connections', 'props': [], 'children': conns + [fix_types(c) for c in keep_conns]})
        else:
            out_nodes.append(fix_types(n))
    fbxwrite.write(OUT_FBX, out_nodes)

    # Manifest
    seg_out = {}
    for name, (parent, pivot, comp, paint) in SEGMENTS.items():
        members = [p for p in pieces if p['segment'] == name]
        lo = np.min([np.array(p['center']) - np.array(p['size']) / 2 for p in members], axis=0)
        hi = np.max([np.array(p['center']) + np.array(p['size']) / 2 for p in members], axis=0)
        seg_out[name] = {
            'parent': parent,
            'pivot': to_studs(pivot, scale).round(4).tolist(),
            'component': comp,
            'paint': paint,
            'boundsCenter': ((lo + hi) / 2).round(4).tolist(),
            'boundsSize': (hi - lo).round(4).tolist(),
        }

    def side_pt(side, yz, xoff=S.LEG_X_OFFSET):
        sx = S.CX + (-xoff if side == 'Left' else xoff)
        return to_studs((sx, yz[0], yz[1]), scale).round(4).tolist()

    anchors = {
        'Muzzle': to_studs((S.CX, *S.MUZZLE), scale).round(4).tolist(),
        'SeatSurface': to_studs((S.CX, *S.SEAT_SURFACE), scale).round(4).tolist(),
    }
    for side in ('Left', 'Right'):
        anchors[side + 'Sole'] = side_pt(side, (0.0, S.J['ankle'][1]))
        anchors[side + 'Toe'] = side_pt(side, (0.0, S.TOE_Z))
        anchors[side + 'Heel'] = side_pt(side, (0.0, S.HEEL_Z))
        anchors[side + 'PistonTop'] = side_pt(side, S.PISTON_TOP, S.PISTON_X_OFFSET)
        anchors[side + 'PistonBottom'] = side_pt(side, S.PISTON_BOTTOM, S.PISTON_X_OFFSET)

    manifest = {
        'version': 1,
        'source': 'assets/source/AT-RT.fbx',
        'scale': scale,
        'segments': seg_out,
        'pieces': pieces,
        'anchors': anchors,
        'totalTriangles': int(len(idx)),
    }
    with open(OUT_JSON, 'w') as f:
        json.dump(manifest, f, indent=1)
    write_luau(manifest)
    return manifest


def v3(v):
    return 'Vector3.new(%s, %s, %s)' % tuple(('%.4f' % x).rstrip('0').rstrip('.') if '.' in ('%.4f' % x) else '%.4f' % x for x in v)


def write_luau(m):
    lines = [
        '--!strict',
        '-- GENERATED by tools/rig/export_rig.py from assets/source/AT-RT.fbx. Do not edit by hand;',
        '-- re-run the script instead. Units are studs in walker model space:',
        '-- origin on the ground under the hip midpoint, -Z forward, +X pilot\'s right, +Y up.',
        '',
        'export type Segment = {',
        '\tName: string,',
        '\tParent: string?,',
        '\tPivot: Vector3,',
        '\tComponent: string,',
        '\tPaint: string,',
        '\tBoundsCenter: Vector3,',
        '\tBoundsSize: Vector3,',
        '}',
        '',
        'export type Piece = {',
        '\tName: string,',
        '\tSegment: string,',
        '\tMaterial: string,',
        '\tTriangles: number,',
        '\tCenter: Vector3,',
        '\tSize: Vector3,',
        '}',
        '',
        'local Manifest = {}',
        '',
        'Manifest.Version = %d' % m['version'],
        'Manifest.Scale = %s' % m['scale'],
        '',
        '-- Parents always appear before their children.',
        'Manifest.SegmentOrder = {',
    ]
    order = []
    remaining = dict(m['segments'])
    while remaining:
        for name in list(remaining):
            parent = remaining[name]['parent']
            if parent is None or parent in order:
                order.append(name)
                del remaining[name]
    for name in order:
        lines.append('\t"%s",' % name)
    lines += ['}', '', 'Manifest.Segments = {} :: { [string]: Segment }']
    for name in order:
        s = m['segments'][name]
        parent = ('"%s"' % s['parent']) if s['parent'] else 'nil'
        lines.append('Manifest.Segments.%s = {' % name)
        lines.append('\tName = "%s",' % name)
        lines.append('\tParent = %s,' % parent)
        lines.append('\tPivot = %s,' % v3(s['pivot']))
        lines.append('\tComponent = "%s",' % s['component'])
        lines.append('\tPaint = "%s",' % s['paint'])
        lines.append('\tBoundsCenter = %s,' % v3(s['boundsCenter']))
        lines.append('\tBoundsSize = %s,' % v3(s['boundsSize']))
        lines.append('}')
    lines += ['', 'Manifest.Pieces = {']
    for p in m['pieces']:
        lines.append('\t{ Name = "%s", Segment = "%s", Material = "%s", Triangles = %d, Center = %s, Size = %s },' % (
            p['name'], p['segment'], p['material'], p['triangles'], v3(p['center']), v3(p['size'])))
    lines += ['} :: { Piece }', '', 'Manifest.Anchors = {']
    for k in sorted(m['anchors']):
        lines.append('\t%s = %s,' % (k, v3(m['anchors'][k])))
    lines += ['}', '', 'return Manifest', '']
    os.makedirs(os.path.dirname(OUT_LUAU), exist_ok=True)
    with open(OUT_LUAU, 'w') as f:
        f.write('\n'.join(lines))


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--scale', type=float, default=1.0, help='studs per source unit')
    args = ap.parse_args()
    man = build(args.scale)
    print('pieces:', len(man['pieces']), 'segments:', len(man['segments']))
    for p in man['pieces']:
        print('  %-26s tris=%5d size=%s' % (p['name'], p['triangles'], p['size']))
    print('wrote', OUT_FBX, OUT_JSON, OUT_LUAU)
