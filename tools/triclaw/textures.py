"""Paints the Triclaw texture set. Works per texel on the parametric coordinates of the mesh,
so folds follow the limbs and nothing stretches. Stage 1 gives height + masks, stage 2 (after
Blender has baked normals and occlusion) composites the final maps."""
import numpy as np
from scipy.ndimage import distance_transform_edt, gaussian_filter
from scipy.spatial import cKDTree
import geometry as g
from geometry import smooth

rng = np.random.default_rng(7)
_perm = np.tile(rng.permutation(256), 3)
_grad = rng.normal(size=(256, 3)); _grad /= np.linalg.norm(_grad, axis=1, keepdims=True)


def perlin(p):
    i = np.floor(p).astype(int); f = p - i; i &= 255
    w = f * f * f * (f * (f * 6 - 15) + 10)
    out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                h = _perm[_perm[_perm[i[:, 0] + dx] + i[:, 1] + dy] + i[:, 2] + dz]
                d = (_grad[h] * (f - [dx, dy, dz])).sum(1)
                out = out + d * np.where(dx, w[:, 0], 1 - w[:, 0]) * np.where(dy, w[:, 1], 1 - w[:, 1]) * np.where(dz, w[:, 2], 1 - w[:, 2])
    return out * 1.6


def fbm(p, octaves=4, gain=.5):
    return sum(gain ** o * perlin(p * 2 ** o + 17.3 * o) for o in range(octaves))


def ridged(p, octaves=3):
    return sum(.5 ** o * (1 - np.abs(perlin(p * 2 ** o + 9.1 * o)) * 2) for o in range(octaves)) / 1.75


def cells(p, jitter=.85):
    """Worley noise: distance to nearest point and to the nearest border, cell id."""
    lo, hi = np.floor(p.min(0)).astype(int) - 1, np.ceil(p.max(0)).astype(int) + 2
    G = np.stack(np.meshgrid(*[np.arange(a, b) for a, b in zip(lo, hi)], indexing='ij'), -1).reshape(-1, 3)
    pts = G + .5 + (np.random.default_rng(3).random(G.shape) - .5) * jitter
    d, i = cKDTree(pts).query(p, k=2, workers=-1)
    return d[:, 0], d[:, 1] - d[:, 0], np.random.default_rng(5).random(len(pts))[i[:, 0]]


def rasterize(d, size):
    """Interpolate part id, params and bind position over the UV sheet, one copy per chart."""
    pid = np.full((size, size), -1); ab = np.zeros((size, size, 2)); pos = np.zeros((size, size, 3))
    sel = d['third'] == 0
    F, P = d['F'][sel], d['part'][sel]
    T = np.concatenate([F[:, [0, 1, 2]], F[:, [0, 2, 3]]]); P = np.r_[P, P]
    uv = d['uv'] * size - .5
    for t, part in zip(T, P):
        a, b, c = uv[t]
        area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
        if abs(area) < 1e-9:
            continue
        x0, y0 = np.floor(np.min([a, b, c], 0)).astype(int); x1, y1 = np.ceil(np.max([a, b, c], 0)).astype(int) + 1
        X, Y = np.meshgrid(np.arange(x0, x1), np.arange(y0, y1))
        w1 = ((X - a[0]) * (c[1] - a[1]) - (Y - a[1]) * (c[0] - a[0])) / area
        w2 = ((b[0] - a[0]) * (Y - a[1]) - (b[1] - a[1]) * (X - a[0])) / area
        w0 = 1 - w1 - w2
        m = (w0 >= -.002) & (w1 >= -.002) & (w2 >= -.002)
        yy, xx = Y[m], X[m]
        w = np.stack([w0[m], w1[m], w2[m]], -1)
        pid[yy, xx] = part; ab[yy, xx] = w @ d['ab'][t]; pos[yy, xx] = w @ d['V'][t]
    return pid, ab, pos


def mix(a, b, t):
    t = np.asarray(t)[..., None] if np.ndim(t) == 1 else t
    return np.asarray(a, float) * (1 - t) + np.asarray(b, float) * t


def ramp(x, *stops):
    xs = [s[0] for s in stops]
    return np.stack([np.interp(x, xs, [s[1][i] for s in stops]) for i in range(3)], -1)


PALE, FLESH, DEEP = (np.array(c) for c in ((.88, .80, .77), (.68, .55, .54), (.27, .15, .16)))
FLUSH, PLATE = (.60, .20, .16), (.145, .15, .185)


def skin(p, wr, along):
    """Leathery hide shared by legs, pelvis and petals. p = 3D coords, wr = wrinkle strength,
    along = coordinate the wrinkles run across. Returns height, crease mask."""
    warp = fbm(p * 1.3, 3)
    q = np.c_[p[:, 0] * 2.3 + warp * .5, p[:, 1] * 2.3 + warp * .4, along * 8.5 + warp * 1.7]
    _, e1, i1 = cells(q)                                    # long wrinkles across the limb
    _, e2, _ = cells(p * 15 + warp[:, None])                # fine leather grain
    c1, c2 = 1 - smooth(0, .24, e1), 1 - smooth(0, .30, e2)
    c1 = c1 * (.45 + .55 * smooth(-.35, .35, fbm(p * 2.1 + 31, 2)))   # folds come and go
    v = ridged(p * 1.9 + 4, 2)
    vein = smooth(.80, .97, v)
    h = -.030 * c1 * wr + .014 * i1 * wr * (1 - c1) - .0055 * c2 + .016 * vein + .012 * warp
    return h, c1 * wr, c2, vein, warp


def paint(d, size):
    pid, ab, pos = rasterize(d, size)
    H = np.zeros((size, size)); C = np.zeros((size, size, 3)); Ro = np.full((size, size), .6); Me = np.zeros((size, size)); Em = np.zeros((size, size))
    for k, name in enumerate(d['names']):
        m = pid == k
        if not m.any():
            continue
        a, b = ab[m].T
        p = pos[m]
        if name == 'leg' or name in ('pelvis', 'throat'):
            p = g.rz(p, -60)
        h, c, r, me, e = PAINT.get(name, claw)(a, b, p, name)
        H[m], C[m], Ro[m], Me[m], Em[m] = h, np.clip(c, 0, 1), r, me, e
    valid = pid >= 0
    iy, ix = distance_transform_edt(~valid, return_distances=False, return_indices=True)
    f = lambda A: A[iy, ix]
    return dict(height=f(H), color=f(C), rough=f(Ro), metal=f(Me), emit=f(Em), pid=f(pid), valid=valid)


def leg(s, f, p, _):
    phi = f * 2 * np.pi
    on = smooth(1.45, 2.2, s)
    cyl = np.c_[np.sin(phi) * .42, np.cos(phi) * .42, s]
    pp = p * (1 - on[:, None]) + cyl * on[:, None]
    h, c1, c2, vein, warp = skin(p, .75 + .25 * on, p[:, 1] * (1 - on) + s * on)
    outer = smooth(-.15, .75, np.cos(phi) + .25 * warp)
    # overlapping armour bands down the outside of the shin
    ph = s * 3.6 + .28 * warp + .30 * np.cos(phi)
    fr = ph - np.floor(ph)
    band = np.where(fr < .86, fr / .86, (1 - fr) / .14)
    bm = outer * smooth(g.S_KNEE - .25, g.S_KNEE + .25, s) * (1 - smooth(g.LEG.length - .1, g.LEG.length + .1, s))
    bm = np.maximum(bm, .55 * outer * smooth(2.0, 2.5, s))
    h = h * (1 - .45 * bm) + .050 * band * bm
    gap = bm * smooth(.80, .97, fr)
    cuff = smooth(g.LEG.length - .05, g.LEG.length + .08, s)
    h = h + cuff * .016 * np.sin(phi * 14 + 3 * warp)
    col = ramp(warp, (-.6, (.50, .37, .39)), (0, FLESH), (.6, (.80, .70, .67)))
    col = mix(col, PALE, .55 * smooth(.35, .85, band) * bm * .8)
    col = mix(col, PLATE, .62 * bm * (1 - .45 * band))
    knee = np.exp(-((s - g.S_KNEE) / .45) ** 2) * outer
    _, ek, ik = cells(np.c_[cyl[:, :2] * 5.2, s * 4.2] + .5 * warp[:, None])   # cracked bone cap
    ck = 1 - smooth(0, .20, ek)
    h = h * (1 - .6 * knee) + knee * (.022 * ik - .030 * ck)
    col = mix(col, PLATE, .55 * knee)
    col = mix(col, (.42, .40, .42), .55 * knee * ik * (1 - ck))
    col = mix(col, DEEP * np.array(.6), .8 * knee * ck)
    col = mix(col, FLUSH, .40 * (1 - outer) * smooth(-.2, .5, warp) + .35 * cuff)
    col = mix(col, DEEP, np.clip(.62 * c1 + .22 * c2 + .75 * gap, 0, .92))
    col = mix(col, (.42, .16, .20), .35 * vein)
    return h, col, .50 - .10 * bm + .18 * c1 + .05 * warp, 0 * s, 0 * s


def pelvis(k, u, p, _):
    ang = np.abs(np.degrees(np.arctan2(p[:, 0], p[:, 1])))
    edge = smooth(30, 57, ang)                              # mirror near the wedge seam so thirds tile
    out = [(1 - edge) * a + edge * b for a, b in zip(skin(p, .75, p[:, 1]), skin(p * [1, 1, 1] * np.c_[np.sign(p[:, 0]), np.ones(len(p)), np.ones(len(p))], .75, p[:, 1]))]
    h, c1, c2, vein, warp = out
    col = ramp(warp, (-.6, (.50, .37, .39)), (0, FLESH), (.6, (.80, .70, .67)))
    rim = smooth(5.12, 5.30, p[:, 2]) * smooth(1.35, 1.12, np.hypot(p[:, 0], p[:, 1]))
    col = mix(col, FLUSH, .22 * smooth(4.7, 3.9, p[:, 2]) + .60 * rim)
    col = mix(col, DEEP, np.clip(.62 * c1 + .22 * c2, 0, .92))
    col = mix(col, (.42, .16, .20), .35 * vein)
    return h, col, .50 + .18 * c1 + .05 * warp, 0 * k, .10 * rim


def petal_out(s, u, p, _):
    q = np.c_[p[:, 0], p[:, 1], p[:, 2]]
    h, c1, c2, vein, warp = skin(q, .85, p[:, 2] - .22 * np.abs(p[:, 0]))
    au = np.abs(u)
    x = u * np.radians(g._width(np.clip(s, 0, 1)))
    # long folds fanning up from the hinge
    fold = ridged(np.c_[x * 3.4 + .25 * warp, s * 1.1, 0 * s + 2.2], 2)
    fm = smooth(.62, .15, s)
    seam = np.exp(-((x + .05 * warp) / .035) ** 2) * smooth(.36, .10, s)
    h = h + .050 * fm * smooth(.55, .95, fold) - .05 * seam
    root = np.exp(-(u / .30) ** 2 - ((s - g.CLAW_S + .02) / .10) ** 2)
    h = h + .02 * root * np.sin(np.arctan2(s - g.CLAW_S, u * .5) * 11)
    lip = smooth(.80, .985, np.maximum(au, smooth(.80, 1.0, s)))
    h = h * (1 - .75 * lip)
    col = ramp(warp - .25 * s, (-.7, (.55, .41, .42)), (0, (.76, .62, .60)), (.5, (.90, .81, .77)))
    col = mix(col, FLUSH, np.clip(.55 * smooth(.45, .95, au) * smooth(.1, .6, s) + .45 * smooth(.62, 1, s) + .25 * smooth(.1, .6, warp), 0, .85))
    col = mix(col, PALE, .40 * smooth(.6, .95, fold) * fm)
    col = mix(col, DEEP, np.clip(.58 * c1 + .20 * c2 + .55 * seam + .30 * root, 0, .92))
    col = mix(col, (.45, .13, .17), .45 * vein)
    col = mix(col, (.80, .33, .22), .80 * lip)
    # glowing gill slits either side of the claw
    gx, gy = np.abs(x) * g.PETAL.at(s * g.PETAL.length)[:, 0], s * g.PETAL.length
    slit, puff = 0 * s, 0 * s
    for i in range(3):
        dx, dy = gx - (.66 + .07 * i), gy - (1.62 + .40 * i)
        al, ac = .82 * dx + .57 * dy, -.57 * dx + .82 * dy - .35 * (.82 * dx + .57 * dy) ** 2
        rr = np.hypot(al / (.36 - .04 * i), ac / .062)
        slit = np.maximum(slit, 1 - smooth(.55, 1.0, rr))
        puff = np.maximum(puff, 1 - smooth(.9, 2.3, np.hypot(al / (.36 - .04 * i), ac / .075)))
    h = h * (1 - .8 * slit) + .045 * puff - .085 * slit
    col = mix(col, FLUSH, .55 * puff * (1 - slit))
    col = mix(col, ramp(slit, (0, (.75, .16, .05)), (1, (1, .62, .16))), smooth(.05, .5, slit))
    e = .30 * lip * smooth(.25, .6, s) + slit + .10 * vein * smooth(.5, .95, au) * smooth(.3, .7, s)
    return h, col, .46 + .20 * c1 - .14 * lip, 0 * s, e


def petal_in(s, u, p, _):
    au = np.abs(u)
    x = u * np.radians(g._width(np.clip(s, 0, 1))) * g.PETAL.at(s * g.PETAL.length)[:, 0]
    y = s * g.PETAL.length
    warp = fbm(np.c_[x, y, 0 * x] * 1.5, 3)
    dens = 9.5
    f1, e1, idc = cells(np.c_[x * dens + .4 * warp, y * dens * 1.15, 0 * x + .5], .62)
    dome = np.clip(1 - (f1 / .72) ** 2, 0, 1) * smooth(0, .16, e1)          # rows of glassy scales
    lip = smooth(.82, .985, np.maximum(au, smooth(.82, 1.0, s)))
    vb = np.abs(np.sin(x * 4.2 / (.35 + s) + .8 * warp))
    vein = smooth(.16, .0, vb) * smooth(.95, .25, s)
    h = .030 * dome * (1 - lip) + .030 * vein * (1 - lip)
    t = np.clip(.95 * np.clip(s, 0, 1) ** 1.5 + .50 * au ** 3 * smooth(.1, .5, s) + .14 * warp, 0, 1.3)
    base = ramp(t, (0, (1.0, .66, .16)), (.28, (.98, .45, .08)), (.52, (.86, .22, .10)), (.72, (.52, .10, .30)), (.95, (.23, .07, .30)), (1.25, (.09, .05, .15)))
    col = base * (.42 + .75 * dome + .12 * idc)[:, None]
    col = mix(col, ramp(t, (0, (1, .90, .45)), (.5, (1, .60, .20)), (.9, (.80, .30, .50)), (1.2, (.4, .2, .5))), .35 * smooth(.65, 1, dome))
    col = mix(col, (1.0, .70, .22), .55 * vein * smooth(.95, .5, t))
    col = mix(col, (.72, .28, .20), .65 * lip)
    e = np.clip(smooth(.90, .15, t) * (.30 + .60 * dome) + .75 * vein * smooth(1.05, .3, t), 0, 1) * (1 - .6 * lip)
    return h, col, .30 + .22 * (1 - dome), 0 * s, e


def throat(k, b, p, _):
    """k runs from the outer rim (0) to the bottom of the gullet (1)"""
    p = np.c_[np.abs(p[:, 0]), p[:, 1:]]
    ang = np.arctan2(p[:, 0], p[:, 1])
    warp = fbm(p * 3, 3)
    fold = np.cos(ang * 21 + 1.2 * warp)
    ribs = np.sin(k * 52 + 2.2 * warp)                      # swallowing rings
    f1, e1, _ = cells(p * 9)
    inside = smooth(.22, .40, k)
    h = .016 * fold * (1 - inside) + .022 * ribs * inside + .010 * smooth(0, .3, e1)
    t = np.clip(k + .06 * warp, 0, 1)
    col = ramp(t, (0, (.46, .15, .14)), (.25, (.40, .09, .10)), (.55, (.62, .13, .07)), (.80, (1, .42, .08)), (1, (1, .74, .24)))
    col = col * (.62 + .22 * (ribs * inside + 1) + .16 * smooth(0, .3, e1))[:, None]
    e = np.clip(smooth(.36, .92, t) * (.62 + .38 * ribs) + .10 * inside, 0, 1)
    return h, col, .24 + .10 * (1 - smooth(0, .3, e1)), 0 * k, e


def claw(t, f, p, name):
    phi = f * 2 * np.pi
    q = np.c_[np.cos(phi) * 1.1, np.sin(phi) * 1.1, t * 1.6]
    warp = fbm(q * 1.2 + 3, 3)
    st = ridged(np.c_[np.cos(phi) * 4.2, np.sin(phi) * 4.2, t * 1.3 + .25 * warp], 3)
    big = name in ('foot_claw', 'petal_claw', 'spur')
    ring = np.sin((t * (46 if big else 18) + 1.6 * warp)) * smooth(.42, .05, t)
    h = (.012 if big else .006) * st + (.010 if big else .004) * ring
    dark = ramp(st + .3 * warp, (.2, (.030, .036, .048)), (.7, (.085, .105, .125)), (1.05, (.25, .30, .33)))
    col = mix(dark, (.36, .23, .20), smooth(.17, .02, t + .05 * warp) * .85)
    col = mix(col, (.62, .66, .66), .22 * smooth(.45, 1, np.cos(phi)) * smooth(.75, 1.0, st))
    if name != 'foot_claw':                                 # amber tips
        col = mix(col, (.86, .58, .20), .80 * smooth(.70, .98, t + .06 * warp))
    else:
        col = mix(col, (.55, .55, .50), .55 * smooth(.86, 1, t))
    if name in ('tooth', 'fang'):                           # bone, stained red at the gum
        col = mix((.34, .10, .08), (.93, .84, .66), smooth(.08, .55, t + .08 * warp)) * (.82 + .18 * st)[:, None]
    return h, col, .24 + .16 * (1 - np.clip(st, 0, 1)) + .25 * smooth(.15, 0, t), .18 * smooth(.1, .3, t), 0 * t


PAINT = {'leg': leg, 'pelvis': pelvis, 'petal_out': petal_out, 'petal_in': petal_in, 'throat': throat}


def composite(maps, ao):
    """Fold occlusion and cavity shading into the colour map (Roblox has no AO slot)."""
    H = maps['height']
    res = H.shape[0] / 2048
    cav = np.clip((H - gaussian_filter(H, 5 * res)) / .016, -1, 1) * .6 + np.clip((H - gaussian_filter(H, 18 * res)) / .035, -1, 1) * .4
    ao = np.clip(ao, 0, 1)
    glow = maps['emit'][..., None]
    shade = (.38 + .62 * ao ** .8)[..., None]
    shade = shade * (1 - .75 * glow) + .75 * glow
    col = maps['color'] * shade
    col = np.where(cav[..., None] > 0, col + (1 - col) * .20 * cav[..., None], col * (1 + .42 * cav[..., None]))
    rough = np.clip(maps['rough'] + .10 * (1 - ao) - .08 * cav, .16, .95)
    return np.clip(col, 0, 1), rough, maps['metal'], np.clip(maps['emit'], 0, 1)
