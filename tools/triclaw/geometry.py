"""Triclaw geometry: every surface is a parametric quad grid, so edge loops, UVs and
skin weights come straight from the same coordinates.

Units are studs. Z is up and the creature faces +Y in Blender (-Z in Roblox).
One third is built (leg + pelvis wedge + petal + maw slice) and repeated at 120 degrees;
the thirds share UV space, which triples the texture density.
"""
import numpy as np
from scipy.interpolate import PchipInterpolator, CubicSpline

rad = np.radians
LEGS = [("FrontRight", 60), ("Back", 180), ("FrontLeft", -60)]
PETALS = [("Front", 0), ("BackRight", 120), ("BackLeft", -120)]


def smooth(a, b, x):
    t = np.clip((np.asarray(x, float) - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def rz(points, deg):
    """Rotate about Z, clockwise seen from above, so 0 = +Y (front) and 90 = +X (right)."""
    c, s = np.cos(rad(deg)), np.sin(rad(deg))
    x, y, z = np.moveaxis(np.asarray(points, float), -1, 0)
    return np.stack([x * c + y * s, -x * s + y * c, z], -1)


# --- leg centreline, in the (radius, height) plane -------------------------------------
LEG_CTRL = np.array([[.45, 4.42], [1.55, 4.98], [2.95, 6.05], [2.62, 3.55], [3.62, 2.05]])
JOINT_HIP, JOINT_KNEE = np.array([.80, 4.60]), np.array([2.86, 5.90])
JOINT_HOCK, JOINT_WRIST = np.array([2.69, 3.55]), np.array([3.58, 2.10])


def _round_corners(ctrl, radius=.34, steps=14):
    out = [ctrl[0]]
    for a, b, c in zip(ctrl[:-2], ctrl[1:-1], ctrl[2:]):
        d1, d2 = (a - b) / np.linalg.norm(a - b), (c - b) / np.linalg.norm(c - b)
        p, q = b + d1 * radius, b + d2 * radius
        t = np.linspace(0, 1, steps)[:, None]
        out.extend((1 - t) ** 2 * p + 2 * t * (1 - t) * b + t ** 2 * q)
    out.append(ctrl[-1])
    return np.array(out)


class Curve2:
    """Arc-length parametrised planar curve."""

    def __init__(self, pts):
        keep = np.r_[True, np.linalg.norm(np.diff(pts, axis=0), axis=1) > 1e-6]
        pts = pts[keep]
        s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
        self.length, self.s, self.pts = s[-1], s, pts

    def at(self, s):
        s = np.asarray(s, float)
        p = np.stack([np.interp(s, self.s, self.pts[:, i]) for i in (0, 1)], -1)
        over = np.clip(s - self.length, 0, None)[..., None]
        end = self.pts[-1] - self.pts[-2]
        return p + over * end / np.linalg.norm(end)

    def tangent(self, s, h=.09):
        d = self.at(np.asarray(s) + h) - self.at(np.clip(np.asarray(s) - h, 0, None))
        return d / np.linalg.norm(d, axis=-1, keepdims=True)

    def nearest(self, p):
        q = np.linspace(0, self.length, 4000)
        return q[np.argmin(np.linalg.norm(self.at(q) - p, axis=1))]


LEG = Curve2(_round_corners(LEG_CTRL))
S_HIP, S_KNEE = LEG.nearest(JOINT_HIP), LEG.nearest(JOINT_KNEE)
S_HOCK, S_WRIST = LEG.nearest(JOINT_HOCK), LEG.nearest(JOINT_WRIST)
_leg_r = PchipInterpolator(
    [0, S_HIP + .45, S_HIP + 1.25, S_KNEE - .40, S_KNEE, S_KNEE + .45, S_KNEE + 1.1, S_HOCK - .45, S_HOCK, S_HOCK + .5,
     S_WRIST - .3, LEG.length + .3],
    [.62, .53, .49, .39, .46, .39, .48, .38, .41, .37, .36, .39])


def leg_radius(s, phi):
    """phi = 0 is the outer/top side of the leg, 180 the inner side."""
    r = _leg_r(np.clip(s, 0, LEG.length + .3))
    top = np.clip(np.cos(phi), 0, 1)
    under = np.clip(-np.cos(phi), 0, 1)
    side = np.abs(np.sin(phi))
    r = r * (1 - .10 * side * smooth(S_HIP + .4, S_HIP + 1.2, s))          # a little flatter side to side
    r = r + .06 * top ** 6 * smooth(S_HIP + .8, S_HIP + 1.6, s)            # dorsal keel
    # long muscle bellies with grooves between them, fading out at the joints
    belly = smooth(S_HIP + .5, S_HIP + 1.0, s) * (1 - .8 * np.exp(-((s - S_KNEE) / .35) ** 2) - .7 * np.exp(-((s - S_HOCK) / .3) ** 2))
    r = r + .035 * belly * np.cos(3 * phi + .55 * np.sin(1.7 * s) * np.sin(phi)) * smooth(LEG.length + .1, LEG.length - .4, s)
    r = r + .17 * top ** 2 * np.exp(-((s - S_KNEE + .06) / .27) ** 2)      # bony knee cap
    r = r + .10 * under ** 2 * np.exp(-((s - S_KNEE - 1.05) / .50) ** 2)   # calf
    r = r + .13 * under ** 3 * np.exp(-((s - S_HOCK + .02) / .27) ** 2)    # mound under the hock spur
    return r


def leg_point(s, phi, r=None):
    r = leg_radius(s, phi) if r is None else r
    c, t = LEG.at(s), LEG.tangent(s)
    n = np.stack([-t[..., 1], t[..., 0]], -1)
    a = r * np.cos(phi)
    return np.stack([r * np.sin(phi), c[..., 0] + n[..., 0] * a, c[..., 1] + n[..., 1] * a], -1)


# --- pelvis: smooth union of a teardrop body and the three legs -------------------------
def _smin(a, b, k):
    h = np.clip(.5 + .5 * (b - a) / k, 0, 1)
    return b * (1 - h) + a * h - k * h * (1 - h)


_Q = np.linspace(0, 2.6, 90)
_QP, _QR = LEG.at(_Q), _leg_r(_Q)


def body_sdf(p):
    p = np.asarray(p, float)
    c = p - [0, 0, 4.72]
    e = np.array([1.13, 1.13, .80])
    k0, k1 = np.linalg.norm(c / e, axis=-1), np.linalg.norm(c / e ** 2, axis=-1)
    d = k0 * (k0 - 1) / np.maximum(k1, 1e-9)
    d = _smin(d, np.linalg.norm(p - [0, 0, 3.86], axis=-1) - .20, .55)     # hanging keel
    for ang in (0, 120, 240):
        q = rz(p, ang)
        dist = np.sqrt(q[..., None, 0] ** 2 + (q[..., None, 1] - _QP[:, 0]) ** 2 + (q[..., None, 2] - _QP[:, 1]) ** 2) - _QR
        d = _smin(d, dist.min(-1), .42)
    return d


def project(p, steps=12):
    p = np.array(p, float)
    h = 1e-3
    for _ in range(steps):
        d = body_sdf(p)
        g = np.stack([(body_sdf(p + h * e) - body_sdf(p - h * e)) / (2 * h) for e in np.eye(3)], -1)
        p -= (np.clip(d, -.12, .12) / np.maximum((g ** 2).sum(-1), .2))[..., None] * g
    return p


# --- petals -----------------------------------------------------------------------------
_pk = np.array([[.86, 4.84], [1.24, 5.36], [1.66, 6.20], [1.74, 6.95], [1.46, 7.85], [1.10, 8.55], [1.08, 9.12], [1.42, 9.58]])
_pt = np.r_[0, np.cumsum(np.linalg.norm(np.diff(_pk, axis=0), axis=1))]
_ps = CubicSpline(_pt, _pk)
PETAL = Curve2(_ps(np.linspace(0, _pt[-1], 400)))
CLAW_S = .43                       # where the petal claw is rooted
_width = PchipInterpolator([0, .30, .50, .68, .82, .91, .965, 1.0], [59.8, 59.4, 56, 49, 40, 27, 14, 0])


def petal_mid(u, s):
    """u in -1..1 across, s in 0..1 from hinge to tip."""
    c = PETAL.at(s * PETAL.length)
    a = rad(_width(np.clip(s, 0, 1))) * u
    au = np.abs(u) * (1 - smooth(.90, 1, s))                # everything converges on one tip vertex
    up = smooth(.42, .85, s)
    r = c[..., 0] * (1 + .055 * np.cos(a * 1.5) - .17 * au ** 2.6 * smooth(.02, .3, s) * (1 - .55 * up))
    r = r + .10 * up * smooth(.72, 1, au) * (1 - smooth(.92, 1, s))        # lips roll outwards
    z = c[..., 1] - .10 * au ** 2 * up
    return np.stack([r * np.sin(a), r * np.cos(a), z], -1)


def petal_normal(u, s, h=.012):
    u, s = np.clip(u, -.985, .985), np.clip(s, .012, .972)
    du = petal_mid(u + h, s) - petal_mid(u - h, s)
    ds = petal_mid(u, s + h) - petal_mid(u, s - h)
    n = np.cross(ds, du)
    return n / np.linalg.norm(n, axis=-1, keepdims=True)


def petal_point(u, s, side):
    edge = np.clip(1 - np.abs(u) ** 5, 0, 1) ** .5 * np.clip(1 - smooth(.80, 1, s) ** 2, 0, 1) ** .5
    th = (.20 - .06 * s) * edge
    off = side * th * .5
    if side > 0:                                            # mound carrying the claw, outside only
        off = off + .20 * np.exp(-(u / .27) ** 2 - ((s - CLAW_S - .012) / .095) ** 2)
    return petal_mid(u, s) + petal_normal(u, s) * off[..., None]


# --- horns ------------------------------------------------------------------------------
def horn(ctrl, r0, sides, rings, flat=1.0, blade=0.0, power=.72):
    """Curved horn along a Bezier in the (radius, height) plane, closing to a point."""
    ctrl = np.array(ctrl, float)
    t = np.linspace(0, 1, rings + 1) ** .93
    fine = np.linspace(0, 1, 300)[:, None]
    if len(ctrl) == 3:
        P = (1 - fine) ** 2 * ctrl[0] + 2 * fine * (1 - fine) * ctrl[1] + fine ** 2 * ctrl[2]
    else:
        P = (1 - fine) ** 3 * ctrl[0] + 3 * fine * (1 - fine) ** 2 * ctrl[1] + 3 * fine ** 2 * (1 - fine) * ctrl[2] + fine ** 3 * ctrl[3]
    cv = Curve2(P)
    phi = np.linspace(0, 2 * np.pi, sides + 1)
    T, F = np.meshgrid(t, phi, indexing='ij')
    s = T * cv.length
    c, tan = cv.at(s), cv.tangent(s, .04)
    n = np.stack([-tan[..., 1], tan[..., 0]], -1)
    r = r0 * np.clip(1 - T, 0, 1) ** power * (.50 + .50 * smooth(-.02, .13, T))   # root narrows inside the flesh
    a, b = r * np.cos(F), r * np.sin(F) * flat * (1 - .25 * blade * smooth(.1, .7, T))
    a = a - blade * r * .35 * np.clip(-np.cos(F), 0, 1) ** 4               # sharpened inner edge
    pos = np.stack([b, c[..., 0] + n[..., 0] * a, c[..., 1] + n[..., 1] * a], -1)
    return pos, T, F / (2 * np.pi), cv.length


def spike(base, direction, bend, length, r0, sides=6, rings=4, curl=.45, **kw):
    """Small horn anywhere in 3D: leaves base along direction and curls towards bend."""
    D = np.asarray(direction, float) / np.linalg.norm(direction)
    U = bend - D * np.dot(bend, D); U /= np.linalg.norm(U)
    pos, a, b, ln = horn([[-.10 * length, 0], [.60 * length, 0], [.92 * length, curl * length]], r0, sides, rings, **kw)
    return np.asarray(base) + pos[..., :1] * np.cross(D, U) + pos[..., 1:2] * D + pos[..., 2:] * U, a, b


# --- mesh assembly ----------------------------------------------------------------------
class Part:
    """Quad grid with per-vertex position, uv (studs, chart-local), params and weights."""

    def __init__(self, name, chart, pos, a, b, uv, weights, flip=False):
        self.name, self.chart = name, chart
        self.pos, self.a, self.b, self.uv, self.w, self.flip = pos, a, b, uv, weights, flip


def grid_uv(a, b, w, h):
    return np.stack([a * w, b * h], -1)


def leg_weights(s, leg):
    k = smooth(S_HIP - .15, S_HIP + .55, s)
    n = smooth(S_KNEE - .30, S_KNEE + .30, s)
    h = smooth(S_HOCK - .26, S_HOCK + .26, s)
    c = smooth(S_WRIST - .10, S_WRIST + .16, s)
    return {"Body": 1 - k, f"Leg_{leg}_Thigh": k * (1 - n), f"Leg_{leg}_Shin": n * (1 - h),
            f"Leg_{leg}_Ankle": h * (1 - c), f"Leg_{leg}_Claw": c}


def petal_weights(s, name):
    a, b = smooth(.20, .46, s), smooth(.56, .82, s)
    base = smooth(.0, .10, s)
    return {"Bulb": 1 - base, f"Petal_{name}_1": base * (1 - a), f"Petal_{name}_2": a * (1 - b), f"Petal_{name}_3": b}


def rigid(weights, shape):
    return {k: np.full(shape, float(v)) for k, v in weights.items() if v > 1e-4}


N = 24                                                     # verts around a leg
RIM_R, RIM_Z = 1.10, 5.30


def third(leg, leg_ang, petal, petal_ang):
    parts = []
    L = lambda p: rz(p, leg_ang)
    Pp = lambda p: rz(p, petal_ang)

    # leg tube. Rings bunch up at the joints so they bend cleanly.
    s0 = 1.35
    q = np.linspace(s0, LEG.length, 1500)
    dens = 1 + 1.7 * sum(np.exp(-((q - j) / .33) ** 2) for j in (S_KNEE, S_HOCK)) + .8 * np.exp(-((q - LEG.length) / .3) ** 2)
    cum = np.r_[0, np.cumsum((dens[1:] + dens[:-1]) / 2)]
    rings = np.interp(np.linspace(0, cum[-1], 36), cum, q)
    phi = np.linspace(0, 2 * np.pi, N + 1)
    S, F = np.meshgrid(rings, phi, indexing='ij')
    pos = leg_point(S, F)
    near = S < 2.0                                          # blend the first rings into the body
    pos[near] = pos[near] * .0 + project(pos[near], 6) if near.any() else pos[near]
    keep = smooth(1.75, 2.0, S)[..., None]
    pos = pos * (1 - keep) + leg_point(S, F) * keep
    # fleshy cuff that rolls over the claw root
    cuff_s = LEG.length + np.array([.07, .13, .15, .10, -.05])
    cuff_r = np.array([.415, .435, .42, .37, .28])
    CS, CF = np.meshgrid(cuff_s, phi, indexing='ij')
    lobes = 1 + .05 * np.cos(3 * CF)
    cpos = leg_point(CS, CF, cuff_r[:, None] * lobes)
    pos = np.concatenate([pos, cpos])
    S = np.concatenate([S, np.broadcast_to(LEG.length + np.array([.10, .20, .27, .34, .46])[:, None], CS.shape)])
    F = np.concatenate([F, CF])
    ln = S.max() - s0
    parts.append(Part("leg", "leg", L(pos), S, F / (2 * np.pi), np.stack([(S - s0), F / (2 * np.pi) * 2.6], -1),
                      leg_weights(np.minimum(S, LEG.length + .2), leg), flip=True))
    parts[-1].size = (ln, 2.6)

    # pelvis wedge: an annulus from the first leg ring out to the wedge boundary
    m = N // 3
    half = m // 2
    top = [np.array([RIM_R * np.sin(rad(x)), RIM_R * np.cos(rad(x)), RIM_Z]) for x in np.linspace(0, 60, half + 1)]
    ctr = np.array([0, 0, 4.72])
    a0 = np.degrees(np.arctan2(RIM_Z - ctr[2], RIM_R))
    down = []
    for al in np.linspace(a0, -90, m + 1)[1:]:
        d = np.array([np.sin(rad(60)) * np.cos(rad(al)), np.cos(rad(60)) * np.cos(rad(al)), np.sin(rad(al))])
        lo, hi = .2, 2.5
        for _ in range(40):
            mid = (lo + hi) / 2
            lo, hi = (mid, hi) if body_sdf(ctr + d * mid) < 0 else (lo, mid)
        down.append(ctr + d * lo)
    right = np.array(top + down)                            # rim centre -> seam -> bottom pole
    left = right[::-1][1:] * [-1, 1, 1]
    bound = np.concatenate([right, left])
    hip = parts[0].pos[0]
    hip = rz(hip, -leg_ang)
    K = 7
    k = np.linspace(0, 1, K + 1)[:, None, None]
    wedge = bound[None] * (1 - k) + hip[None] * k
    inner = project(wedge[1:-1])
    full = np.concatenate([wedge[:1], inner, wedge[-1:]])
    for _ in range(6):                                      # relax then snap back to the surface
        f = full[:, :-1]
        avg = (np.roll(f, 1, 1) + np.roll(f, -1, 1))[1:-1] * .25 + (f[2:] + f[:-2]) * .25
        f = f.copy()
        f[1:-1] = project(avg * .6 + f[1:-1] * .4, 4)
        full = np.concatenate([f, f[:, :1]], 1)
    KK, UU = np.meshgrid(np.linspace(0, 1, K + 1), np.linspace(0, 1, N + 1), indexing='ij')
    rr = np.hypot(full[..., 0], full[..., 1])
    kw = leg_weights(np.array([rings[0]]), leg)
    t = KK ** 1.3
    w = {b: v[0] * t for b, v in kw.items()}
    w["Body"] = w.get("Body", 0) + (1 - t)
    parts.append(Part("pelvis", "pelvis", L(full), KK, UU, grid_uv(UU, KK, 8.2, 1.35), w, flip=True))

    # maw: over a lip, then a funnel down into the body. The Maw bone can thrust it out.
    prof = np.array([[RIM_R, RIM_Z], [1.07, 5.40], [.97, 5.43], [.88, 5.32], [.82, 5.10], [.73, 4.86], [.61, 4.64], [.45, 4.45], [.24, 4.32], [0, 4.27]])
    dl = np.r_[0, np.cumsum(np.linalg.norm(np.diff(prof, axis=0), axis=1))]
    aa = np.linspace(-60, 60, m + 1)
    TT, AA = np.meshgrid(np.arange(len(prof)), aa, indexing='ij')
    pr = prof[TT]
    pos = np.stack([pr[..., 0] * np.sin(rad(AA)), pr[..., 0] * np.cos(rad(AA)), pr[..., 1]], -1)
    mw = smooth(5.40, 4.95, pr[..., 1]) * (TT > 2)
    parts.append(Part("throat", "throat", L(pos), dl[TT] / dl[-1], (AA + 60) / 120,
                      grid_uv((AA + 60) / 120, dl[TT] / dl[-1], 2.4, dl[-1]), {"Body": 1 - mw, "Maw": mw}))

    small = lambda name, chart, p, a, b, w: parts.append(
        Part(name, chart, p, a, b, grid_uv(b, a, *((.55, .85) if chart == "tooth" else (.75, .9))), rigid(w, a.shape), flip=True))
    pw = lambda s_: {k_: float(v[0]) for k_, v in petal_weights(np.array([s_]), petal).items()}

    # flytrap fangs along both petal edges, staggered so neighbours interlock when shut
    for sign, stations in ((1, (.47, .59, .71, .83)), (-1, (.53, .65, .77, .885))):
        for q_ in stations:
            u0 = np.array(sign * .96)
            e0, e1 = petal_mid(u0, np.array(q_)), petal_mid(u0 * .86, np.array(q_))
            up_ = petal_mid(u0, np.array(q_ + .03)) - e0
            out_ = petal_normal(u0 * .9, np.array(q_))
            d_ = (e0 - e1) / np.linalg.norm(e0 - e1) + .35 * up_ / np.linalg.norm(up_) + .30 * out_
            sc = 1.0 + .35 * np.sin(np.pi * (q_ - .40) / .55)
            p, a, b = spike(e0, d_, up_ / np.linalg.norm(up_) - .25 * out_, .50 * sc, .085 * sc)
            small("fang", "tooth", Pp(p), a, b, pw(q_))

    # crown of spines flanking the big petal claw
    for u_, q_, ln_ in ((.40, .60, .62), (-.40, .60, .62), (.34, .76, .46), (-.34, .76, .46)):
        n_ = petal_normal(np.array(u_), np.array(q_))
        p, a, b = spike(petal_point(np.array(u_), np.array(q_), 1.) - .09 * n_, n_ + [0, 0, .55], np.array([0, 0, 1.]), ln_, .115 * ln_ / .5, rings=5)
        small("crown", "thorn", Pp(p), a, b, pw(q_))

    # three rings of teeth spiralling down the funnel, all leaning inwards
    for ring, (tr, tz, ln_, start) in enumerate(((.86, 5.26, .56, -45), (.76, 4.92, .46, -35), (.63, 4.66, .34, -25))):
        for ta in np.arange(start, start + 119, 30):
            c_ = rz(np.array([0, 1., 0]), ta)
            p, a, b = spike(c_ * tr + [0, 0, tz], -.55 * c_ + [0, 0, .85], -c_, ln_, .085 - .012 * ring, curl=.55)
            k_ = float(smooth(5.40, 4.95, tz))
            small("tooth", "tooth", L(p), a, b, {"Body": 1 - k_, "Maw": k_})

    # petal, outer and inner skins sharing their border
    nu, ns = 16, 22
    u = np.sin(np.linspace(-1, 1, nu + 1) * np.pi / 2 * .86) / np.sin(np.pi / 2 * .86)
    s = np.linspace(0, 1, ns + 1) ** .96
    Sg, Ug = np.meshgrid(s, u, indexing='ij')
    x = Ug * rad(_width(Sg)) * PETAL.at(Sg * PETAL.length)[..., 0]
    uv = np.stack([x * 1.54 / np.abs(x).max() + 1.56, Sg * 4.66], -1)
    for name, side in (("petal_out", 1.), ("petal_in", -1.)):
        parts.append(Part(name, name, Pp(petal_point(Ug, Sg, side)), Sg, Ug, uv, petal_weights(Sg, petal), flip=side < 0))

    # horns. Each is rigid to whatever it is rooted in.
    root = petal_point(np.array([0.]), np.array([CLAW_S]), 1.)[0]
    pos, a, b, ln = horn([[root[1] - .27, root[2] - .13], [root[1] + .66, root[2] + .22], [root[1] + .46, root[2] + 1.65],
                          [root[1] - .22, root[2] + 2.75]], .29, 12, 13, flat=.92, blade=.4, power=.80)
    w0 = {k_: float(v[0]) for k_, v in petal_weights(np.array([CLAW_S]), petal).items()}
    parts.append(Part("petal_claw", "petal_claw", Pp(pos), a, b, grid_uv(b, a, 1.36, ln - .04), rigid(w0, a.shape), flip=True))

    e = LEG.at(LEG.length)
    d = LEG.tangent(LEG.length)
    pos, a, b, ln = horn([e - d * .20, e + d * 1.15 + [.10, .22], [4.98, 1.12], [5.35, 0.0]], .40, 14, 16, flat=.80, blade=.8, power=.80)
    parts.append(Part("foot_claw", "foot_claw", L(pos), a, b, grid_uv(b, a, 1.7, ln), rigid({f"Leg_{leg}_Claw": 1}, a.shape), flip=True))

    h = LEG.at(S_HOCK)
    pos, a, b, ln = horn([h + [-.22, .02], h + [-.88, .12], h + [-.98, 1.42]], .235, 10, 9, flat=.85, blade=.3, power=.78)
    parts.append(Part("spur", "spur", L(pos), a, b, grid_uv(b, a, 1.1, ln), rigid({f"Leg_{leg}_Ankle": .5, f"Leg_{leg}_Shin": .5}, a.shape), flip=True))

    kn = LEG.at(S_KNEE)
    for i, (off, tipd, r0, wt) in enumerate((([.16, .36], [.56, 1.22], .175, {f"Leg_{leg}_Thigh": .5, f"Leg_{leg}_Shin": .5}),
                                             ([-.42, .22], [-.32, .74], .105, {f"Leg_{leg}_Thigh": 1}),
                                             ([.30, -.32], [.82, .06], .105, {f"Leg_{leg}_Shin": 1}))):
        o, tp = np.array(off), np.array(tipd)
        mid_ = (o + tp) / 2 + np.array([.10, -.04])
        pos, a, b, ln = horn([kn + o * .80, kn + mid_, kn + tp], r0, 8, 6, power=.8)
        parts.append(Part(f"thorn{i}", "thorn", L(pos), a, b, grid_uv(b, a, .75, .9), rigid(wt, a.shape), flip=True))
    return parts


# --- UV atlas (shared by the three thirds), in studs on a 9.8 x 9.8 sheet -----------------
SHEET = 9.8
CHARTS = {                          # chart: (x, y, width, height of the chart content, rotate, scale)
    "petal_out": (.06, .06), "petal_in": (3.30, .06), "foot_claw": (6.55, .08), "petal_claw": (8.32, .08),
    "spur": (6.55, 3.46), "thorn": (7.78, 3.50), "tooth": (8.70, 3.50),
    "leg": (.08, 5.02), "pelvis": (.08, 7.78), "throat": (7.20, 7.40),
}


def atlas_uv(part):
    x, y = CHARTS[part.chart]
    uv = part.uv.copy()
    if part.chart == "pelvis":
        uv = uv * [.84, 1.35]
    if part.chart == "leg":
        uv = uv * [1.0, 1.0]
    if part.chart == "throat":
        uv = uv * [1.02, 1.05]
    return (uv + [x, y]) / SHEET


def assemble():
    """Returns merged arrays: vertices, faces, per-loop uv, per-vertex weights, per-loop params."""
    V, Fc, UV, W, PA, PN, TH = [], [], [], [], [], [], []
    base = 0
    names, charts = [], set()
    for t, ((leg, la), (pt, pa)) in enumerate(zip(LEGS, PETALS)):
        for p in third(leg, la, pt, pa):
            r, c = p.pos.shape[:2]
            idx = np.arange(r * c).reshape(r, c) + base
            q = np.stack([idx[:-1, :-1], idx[:-1, 1:], idx[1:, 1:], idx[1:, :-1]], -1).reshape(-1, 4)
            if not p.flip:
                q = q[:, ::-1]
            V.append(p.pos.reshape(-1, 3)); Fc.append(q); UV.append(atlas_uv(p).reshape(-1, 2))
            PA.append(np.stack([p.a, p.b], -1).reshape(-1, 2))
            if p.name not in names:
                names.append(p.name)
            PN.append(np.full(len(q), names.index(p.name)))
            TH.append(np.full(len(q), 1 if p.chart in charts else 0)); charts.add(p.chart)   # 0 = the copy that gets baked
            W.append({k: v.reshape(-1) for k, v in p.w.items()})
            base += r * c
    n = base
    bones = sorted({k for w in W for k in w})
    M = np.zeros((n, len(bones)))
    o = 0
    for w, v in zip(W, V):
        for k, arr in w.items():
            M[o:o + len(v), bones.index(k)] = arr
        o += len(v)
    return dict(V=np.concatenate(V), F=np.concatenate(Fc), uv=np.concatenate(UV), ab=np.concatenate(PA),
                part=np.concatenate(PN), third=np.concatenate(TH), names=names, bones=bones, W=M)


def skeleton():
    """name -> (parent, head, tail)"""
    b = {"Root": (None, (0, 0, 0), (0, 0, 1.0)), "Body": ("Root", (0, 0, 4.45), (0, 0, 4.95)),
         "Bulb": ("Body", (0, 0, 4.95), (0, 0, 5.5)), "Maw": ("Bulb", (0, 0, 4.35), (0, 0, 5.05))}
    for name, ang in LEGS:
        P = lambda p: tuple(rz(np.array([0, p[0], p[1]]), ang))
        e = f"Leg_{name}_"
        b[e + "Thigh"] = ("Body", P(LEG.at(S_HIP)), P(LEG.at(S_KNEE)))
        b[e + "Shin"] = (e + "Thigh", P(LEG.at(S_KNEE)), P(LEG.at(S_HOCK)))
        b[e + "Ankle"] = (e + "Shin", P(LEG.at(S_HOCK)), P(LEG.at(S_WRIST)))
        b[e + "Claw"] = (e + "Ankle", P(LEG.at(S_WRIST)), P((5.35, 0)))
    for name, ang in PETALS:
        k = [petal_mid(np.array(0.), np.array(x)) for x in (.06, .34, .69, 1.)]
        k[1] = petal_mid(np.array(.5), np.array(.34)) * [0, 1, 1]           # ignore the claw mound
        k = [tuple(rz(x, ang)) for x in k]
        e = f"Petal_{name}_"
        b[e + "1"] = ("Bulb", k[0], k[1]); b[e + "2"] = (e + "1", k[1], k[2]); b[e + "3"] = (e + "2", k[2], k[3])
    return b
