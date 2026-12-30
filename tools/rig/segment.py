"""Assign every triangle of the AT-RT source mesh to a rig segment.

Source space is the FBX geometry space of assets/source/AT-RT.fbx:
Y up, -Z forward (the gun and toes point to -Z), +X is the pilot's right.
The joint pivots below were measured from the bolt/disc components of the
mesh (each joint is a ring of bolts around a pin whose axis is X).
"""
import numpy as np

from fbxparse import val

CX = -19.9136  # symmetry plane (barrel centre line)
LEG_X_OFFSET = 2.355  # leg centre line distance from CX
PISTON_X_OFFSET = 1.335

# (y, z) joint pivots of a leg; identical for both sides.
J = {
    'hip': (9.305, 42.90),
    'knee': (8.50, 46.28),   # rear knee
    'hock': (4.71, 48.16),   # front knee
    'ankle': (1.42, 46.67),  # ankle pin
}
GUN_PIVOT = (9.20, 39.10)
MUZZLE = (9.2377, 33.8922)
PISTON_TOP = (11.351, 43.446)     # on the hull
PISTON_BOTTOM = (8.844, 44.439)   # on the thigh
SEAT_SURFACE = (11.85, 45.05)     # top of the seat cushion, centre line
TOE_Z = 42.12
HEEL_Z = 47.23

MATERIALS = ['Mainn1', 'Upperleg21', 'Atrt1', 'Atrt0051', 'Main1', 'Atrt0081']
M_GREY, M_LEG, M_HULL, M_LAMP, M_PELVIS, M_GUN = range(6)


def mesh_arrays(nodes):
    top = {n['name']: n for n in nodes}
    geo = [o for o in top['Objects']['children'] if o['name'] == 'Geometry'][0]
    g = {c['name']: c for c in geo['children']}
    V = np.array(val(g['Vertices']['props'][0]), dtype=np.float64).reshape(-1, 3)
    PI = np.array(val(g['PolygonVertexIndex']['props'][0]), dtype=np.int64)
    if len(PI) % 3 != 0 or not np.all(PI[2::3] < 0):
        raise ValueError('expected a triangulated mesh')
    idx = np.where(PI < 0, ~PI, PI).reshape(-1, 3)
    mat = np.array(val([x for x in g['LayerElementMaterial']['children'] if x['name'] == 'Materials'][0]['props'][0]))
    return top, g, V, idx, mat


def components(V, idx):
    """Union-find over shared vertices; returns a component id per triangle."""
    parent = np.arange(len(V))

    def find(a):
        r = a
        while parent[r] != r:
            r = parent[r]
        while parent[a] != r:
            parent[a], a = r, parent[a]
        return r

    for t in idx:
        a, b, c = find(t[0]), find(t[1]), find(t[2])
        parent[b] = a
        parent[c] = a
    roots = np.array([find(i) for i in range(len(V))])
    return roots[idx[:, 0]]


def _seg_dist(p, a, b):
    a = np.array(a)
    b = np.array(b)
    ab = b - a
    t = np.clip(((p - a) @ ab) / (ab @ ab), 0, 1)
    return np.linalg.norm(p - (a + np.outer(t, ab)), axis=1)


def classify(V, idx, mat, tri_root):
    seg = np.empty(len(idx), dtype=object)
    for r in np.unique(tri_root):
        tm = np.where(tri_root == r)[0]
        pts = V[np.unique(idx[tm].ravel())]
        mn, mx = pts.min(0), pts.max(0)
        c = (mn + mx) / 2
        e = mx - mn
        m = np.bincount(mat[tm], minlength=6).argmax()
        side = 'Left' if c[0] < CX else 'Right'
        yz = np.array([[c[1], c[2]]])
        if m == M_GUN:
            seg[tm] = 'Gun'
            continue
        if m == M_LEG:
            # Joint discs and pins stay whole on the distal segment.
            joint_owner = {'hip': ('Thigh', 0.80), 'knee': ('Calf', 0.62), 'hock': ('Shin', 0.62), 'ankle': ('Foot', 0.55)}
            assigned = None
            for jn, (segname, rad) in joint_owner.items():
                jy, jz = J[jn]
                if np.hypot(c[1] - jy, c[2] - jz) < rad and max(e[1], e[2]) < 2 * rad + 0.25:
                    assigned = segname
                    break
            if assigned is None:
                d = {
                    'Thigh': _seg_dist(yz, J['hip'], J['knee'])[0],
                    'Calf': _seg_dist(yz, J['knee'], J['hock'])[0],
                    'Shin': _seg_dist(yz, J['hock'], J['ankle'])[0],
                }
                if c[1] < 1.75 and c[2] < 47.6:
                    d['Foot'] = 0.0
                assigned = min(d, key=d.get)
            seg[tm] = side + assigned
            continue
        # Hydraulic pistons: parts lying along the hull->thigh piston line.
        if m in (M_GREY, M_HULL) and 0.85 < abs(c[0] - CX) < 1.95:
            pa = np.array(PISTON_TOP)
            pb = np.array(PISTON_BOTTOM)
            ab = pb - pa
            q = pts[:, 1:3]
            t = ((q - pa) @ ab) / (ab @ ab)
            perp = np.linalg.norm(q - (pa + np.outer(t, ab)), axis=1)
            tmin_ok = t.min() > (0.05 if m == M_HULL else -0.25)
            if perp.max() < 0.45 and tmin_ok and t.max() < 1.25:
                seg[tm] = side + ('PistonUpper' if t.mean() < 0.5 else 'PistonLower')
                continue
        if m == M_PELVIS:
            seg[tm] = 'Pelvis'
            continue
        if m == M_GREY and c[2] > 43.4 and c[1] > 10.0:
            seg[tm] = 'Seat'
            continue
        seg[tm] = 'Hull'
    return seg.astype(str)
