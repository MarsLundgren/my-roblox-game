import sys
import numpy as np
from PIL import Image, ImageDraw
sys.path.insert(0, 'tools')
from segment import load
top, g, V, idx, mat = load('fbx.pkl')
seg = np.load('tri_seg.npy')
names = sorted(set(seg.tolist()))
palette = {}
base = [(230,80,80),(80,200,90),(80,140,240),(240,200,60),(200,90,220),(60,210,210),(250,140,40),(160,160,160),(255,255,255),(140,90,40)]
for i, n in enumerate(names): palette[n] = base[i % len(base)]
T = V[idx]
N = np.cross(T[:,1]-T[:,0], T[:,2]-T[:,0]); N /= (np.linalg.norm(N, axis=1, keepdims=True) + 1e-9)
def render(h, v, d, sgn, fname, mask=None):
    S = 60
    hmin, hmax = V[:, h].min(), V[:, h].max(); vmin, vmax = V[:, v].min(), V[:, v].max()
    W = int((hmax - hmin) * S) + 80; H = int((vmax - vmin) * S) + 80
    img = Image.new('RGB', (W, H), (20, 20, 28)); dr = ImageDraw.Draw(img)
    depth = T[:, :, d].mean(1) * sgn
    order = np.argsort(depth)
    light = np.zeros(3); light[d] = sgn; light[v] += 0.6; light /= np.linalg.norm(light)
    shade = np.clip(np.abs(N @ light), 0.25, 1.0)
    for k in order:
        if mask is not None and not mask[k]: continue
        pts = [((p[h] - hmin) * S + 40, (vmax - p[v]) * S + 40) for p in T[k]]
        c = tuple(int(x * shade[k]) for x in palette[seg[k]])
        dr.polygon(pts, fill=c)
    y0 = 10
    for n in names:
        dr.rectangle([W - 170, y0, W - 158, y0 + 10], fill=palette[n]); dr.text((W - 152, y0 - 1), n, fill=(255,255,255)); y0 += 15
    img.save(fname)
render(2, 1, 0, +1, 'renders/seg_side.png')
render(0, 1, 2, -1, 'renders/seg_front.png')
left = (V[idx][:, :, 0].mean(1) < -19.92)
render(2, 1, 0, -1, 'renders/seg_side_leftonly_inner.png', mask=left)
