"""Demo clips (Idle, Walk, Bloom) keyed on the Triclaw bones. Feet are held on the ground
with a small least-squares IK over thigh yaw + the three hinges of each leg."""
import numpy as np
import bpy
from mathutils import Matrix, Quaternion, Vector
from scipy.optimize import least_squares
import geometry as g

FPS = 30
X = Vector((1, 0, 0))


class Leg:
    def __init__(self, rig, name):
        self.names = [f'Leg_{name}_{p}' for p in ('Thigh', 'Shin', 'Ankle', 'Claw')]
        b = [rig.data.bones[n] for n in self.names]
        self.rest = [np.array(x.matrix_local) for x in b]
        self.body = np.array(rig.data.bones['Body'].matrix_local)
        self.rel = [np.linalg.inv(self.body) @ self.rest[0]] + [np.linalg.inv(a) @ c for a, c in zip(self.rest, self.rest[1:])]
        self.up = (np.linalg.inv(self.rest[0]) @ [0, 0, 1, 0])[:3]
        self.tip = np.array([0, b[3].length, 0, 1.])
        self.home = (self.rest[3] @ self.tip)[:3]

    @staticmethod
    def rot(axis, a):
        c, s = np.cos(a), np.sin(a); x, y, z = axis; C = 1 - c
        return np.array([[c + x * x * C, x * y * C - z * s, x * z * C + y * s, 0], [y * x * C + z * s, c + y * y * C, y * z * C - x * s, 0],
                         [z * x * C - y * s, z * y * C + x * s, c + z * z * C, 0], [0, 0, 0, 1.]])

    def fk(self, q, body):
        m = body @ self.rel[0] @ self.rot(self.up, q[0]) @ self.rot((1, 0, 0), q[1])
        m = m @ self.rel[1] @ self.rot((1, 0, 0), q[2]) @ self.rel[2] @ self.rot((1, 0, 0), q[3]) @ self.rel[3]
        return (m @ self.tip)[:3]

    def solve(self, target, body, q0):
        f = lambda q: np.r_[(self.fk(q, body) - target) * 30, q * [.1, .25, .25, .5], (q - q0) * .15]
        r = least_squares(f, q0, method='lm')
        return r.x

    def quats(self, q):
        return [Quaternion(self.up, q[0]) @ Quaternion(X, q[1]), Quaternion(X, q[2]), Quaternion(X, q[3]), Quaternion(X, 0)]


def clip(rig, legs, name, frames, fn):
    """fn(phase) -> body offset, body tilt (x, y, z radians), foot offsets, petal degrees [3x3], maw lift"""
    act = bpy.data.actions.new(name); act.use_fake_user = True
    rig.animation_data_create(); rig.animation_data.action = act
    pb = rig.pose.bones
    R = pb['Body'].bone.matrix_local
    q = [np.zeros(4) for _ in legs]
    worst = 0
    for lap in (0, 1):                                      # second lap closes the loop
        for f in range(frames + 1):
            off, tilt, feet, petals, lift = fn((f % frames) / frames)
            W = Matrix.Translation(Vector(off)) @ Matrix.Translation(R.translation) @ \
                (Matrix.Rotation(tilt[2], 4, 'Z') @ Matrix.Rotation(tilt[0], 4, 'X') @ Matrix.Rotation(tilt[1], 4, 'Y')) @ Matrix.Translation(-R.translation)
            body = np.array(W @ R)
            for i, l in enumerate(legs):
                q[i] = l.solve(l.home + feet[i], body, q[i])
                worst = max(worst, np.linalg.norm(l.fk(q[i], body) - l.home - feet[i]))
            if not lap:
                continue
            basis = R.inverted() @ W @ R
            keys = {'Body': (basis.to_quaternion(), basis.to_translation()), 'Maw': (Quaternion(), Vector((0, lift, 0)))}
            for l, qq in zip(legs, q):
                keys.update({n: (k, None) for n, k in zip(l.names, l.quats(qq))})
            for (n, _), row in zip(g.PETALS, petals):
                keys.update({f'Petal_{n}_{j + 1}': (Quaternion(X, np.radians(a)), None) for j, a in enumerate(row)})
            for n, (rot, loc) in keys.items():
                b = pb[n]; b.rotation_mode = 'QUATERNION'
                rot = rot.copy()
                if f and b.rotation_quaternion.dot(rot) < 0:
                    rot.negate()
                b.rotation_quaternion = rot
                b.keyframe_insert('rotation_quaternion', frame=f)
                if loc is not None:
                    b.location = loc; b.keyframe_insert('location', frame=f)
    print(f'clip {name}: {frames} frames, worst foot error {worst:.4f} studs')


def add_clips(rig):
    sc = bpy.context.scene; sc.render.fps = FPS
    legs = [Leg(rig, n) for n, _ in g.LEGS]
    tau = 2 * np.pi
    zero = np.zeros((3, 3))

    def idle(p):
        s = np.sin(tau * p)
        pet = [[7 + 6 * np.sin(tau * p - .7 * i - .3), 3 + 4 * np.sin(tau * p - .7 * i - .9), 2 + 4 * np.sin(tau * p - .7 * i - 1.5)] for i in range(3)]
        return (.08 * np.sin(tau * p + 1), .05 * np.cos(tau * p), -.10 + .16 * s), (.03 * np.cos(tau * p), .02 * s, 0), zero, pet, .06 * np.sin(2 * tau * p)

    stride, swing = 2.6, .34

    def walk(p):
        feet, load = [], np.zeros(2)
        for i, (n, ang) in enumerate(g.LEGS):
            t = (p + i / 3) % 1
            if t < swing:
                k = t / swing; e = k * k * (3 - 2 * k)
                y, z = stride * (e - .5), 1.25 * np.sin(np.pi * k) ** 1.2
                load += np.array([np.sin(g.rad(ang)), np.cos(g.rad(ang))]) * -np.sin(np.pi * k)
            else:
                y, z = stride * (.5 - (t - swing) / (1 - swing)), 0
            feet.append(np.array([0, y, z]))
        w = 3 * tau * p
        pet = [[5 + 4 * np.sin(w - 1 - .8 * i), 2 + 4 * np.sin(w - 1.7 - .8 * i), 4 * np.sin(w - 2.4 - .8 * i)] for i in range(3)]
        return (.34 * load[0], .34 * load[1], -.22 + .10 * np.cos(w - .4)), (.05 * load[1] - .05, -.07 * load[0], .05 * np.sin(tau * p)), feet, pet, .05 * np.sin(w)

    def bloom(p):
        """crouch and squeeze shut, burst open, shudder, fold back"""
        S = g.smooth
        crouch = S(0, .20, p) * (1 - S(.22, .31, p))
        opened = S(.23, .32, p) * (1 - S(.76, .97, p))
        over = np.exp(-((p - .335) / .03) ** 2) * 9
        shake = np.sin(p * tau * 14) * S(.34, .40, p) * (1 - S(.60, .74, p))
        pet = []
        for i in range(3):
            j = np.sin(p * tau * 14 + 2.1 * i) * S(.34, .40, p) * (1 - S(.60, .74, p))
            pet.append([60 * opened + over + 2.2 * j - 2.5 * crouch, 18 * opened + over * 1.2 + 3 * j, 10 * opened + over * 1.6 + 4 * j])
        return (.04 * shake, 0, -.95 * crouch + .42 * opened), (-.10 * crouch + .10 * opened, .012 * shake, 0), zero, pet, (.55 + .10 * shake) * opened - .12 * crouch

    clip(rig, legs, 'Idle', 90, idle)
    clip(rig, legs, 'Walk', 42, walk)
    clip(rig, legs, 'Bloom', 105, bloom)
    rig.animation_data.action = None
    sc.frame_start, sc.frame_end = 0, 105
