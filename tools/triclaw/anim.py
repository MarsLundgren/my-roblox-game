"""Triclaw animation set.

Each clip is a function of time that returns body, head, petal and foot channels. Those go through
  1. springs: head and petals lag, overshoot and flutter from the body's own acceleration
  2. IK: every claw tip is solved to its foot target, so planted feet never slide
  3. a floor pass that stops hanging petals passing through the ground
and are then keyed on the bones. Units: studs, degrees, seconds. +Y is forward here (-Z in Roblox).
"""
import numpy as np
from scipy.interpolate import Akima1DInterpolator, PchipInterpolator
from scipy.optimize import least_squares
import geometry as g
from geometry import smooth

FPS = 60
TAU = 2 * np.pi
FR, BK, FL = 0, 1, 2                                         # order of g.LEGS
OUT = np.array([[np.sin(g.rad(a)), np.cos(g.rad(a)), 0] for _, a in g.LEGS])
P_OUT = np.array([[np.sin(g.rad(a)), np.cos(g.rad(a)), 0] for _, a in g.PETALS])


# --- channel helpers ----------------------------------------------------------------------
def curve(t, *keys):
    """Smooth curve through (time, value) keys that never overshoots them."""
    k = np.array(keys, float)
    return PchipInterpolator(k[:, 0], k[:, 1])(np.clip(t, k[0, 0], k[-1, 0]))


def path(t, *keys):
    """Rounded 3D path through (time, x, y, z) keys. Flat stretches stay flat."""
    k = np.array(keys, float)
    p = Akima1DInterpolator(k[:, 0], k[:, 1:], method='makima')(np.clip(t, k[0, 0], k[-1, 0]))
    p[:, 2] = np.maximum(p[:, 2], min(0, k[:, 3].min()))
    return p


def step(t, a, b, start, end, lift):
    """Foot goes from offset a to b between two times, planted before and after."""
    s = np.clip((t - a) / (b - a), 0, 1)
    e = s * s * s * (s * (6 * s - 15) + 10)
    p = np.asarray(start, float) + (np.asarray(end, float) - start) * e[:, None]
    p[:, 2] += lift * np.sin(np.pi * s ** .85) ** 1.4
    return p


def bump(t, at, width):
    return np.exp(-((t - at) / width) ** 2)


def noise(t, seed, *freqs):
    r = np.random.default_rng(seed)
    return sum(np.sin(TAU * f * t + r.uniform(0, TAU)) for f in freqs) / len(freqs)


class Pose:
    """All channels of one clip, sampled at times t."""

    def __init__(self, t):
        n = len(t)
        self.t = t
        self.pos = np.zeros((n, 3)); self.pos[:, 2] = -.12
        self.pitch, self.roll, self.yaw = np.zeros(n), np.zeros(n), np.zeros(n)   # + = nose up, lean right, turn left
        self.hpitch, self.hroll, self.hyaw = np.full(n, -1.5), np.zeros(n), np.zeros(n)
        self.open = np.full((n, 3), 7.)                     # Front, BackRight, BackLeft
        self.curl = np.full((n, 3), 3.)
        self.maw = np.zeros(n)
        self.feet = np.zeros((n, 3, 3))
        self.ankle, self.claw = np.zeros((n, 3)), np.zeros((n, 3))   # + curls the claw under
        self.limp = np.zeros(n)                             # 1 = petals hang loose

    def petals(self, o, c=None, front=1.0):
        self.open = np.stack([o * front, o, o], 1)
        if c is not None:
            self.curl = np.stack([c * front, c, c], 1)


# --- clips --------------------------------------------------------------------------------
def idle(t):
    """Slow double breath, a look to each side, one restless tap of the front left claw."""
    p, T = Pose(t), 5.0
    w, slow = TAU * t / 2.5, TAU * t / T
    p.pos[:, 0] = .17 * np.sin(slow + np.pi + .15)
    p.pos[:, 1] = .07 * np.sin(slow + 1)
    p.pos[:, 2] = -.14 + .11 * np.sin(w) + .02 * np.sin(2 * w + 1)
    p.pitch = 1.0 * np.sin(w + .5); p.roll = 1.7 * np.sin(slow + np.pi - .2); p.yaw = 1.2 * np.sin(slow + .6)
    look = lambda x: curve(x % T, (0, 0), (.35, 0), (1.0, -11), (2.0, -9.5), (2.65, 8), (3.9, 9.5), (4.7, 0), (5.0, 0))
    p.hyaw = look(t); p.hroll = -.45 * look(t - .12) - p.roll * .6
    p.hpitch = -1.5 + 1.6 * np.sin(w - .5) - 1.5 * np.sin(slow)
    for i in range(3):
        p.open[:, i] = 7 + 4.2 * np.sin(w - .5 - .35 * i)
        p.curl[:, i] = 3 + 4.5 * np.sin(w - 1.1 - .35 * i)
    p.open[:, 2] += 7 * bump(t, 1.32, .07) + 4 * bump(t, 1.52, .06)          # nervous petal twitch
    p.open[:, 1] += 6 * bump(t, 4.12, .07)
    p.maw = .06 * np.sin(w - .3)
    tap = step(t, 2.62, 2.98, (0, 0, 0), (0, 0, 0), .75) + step(t, 3.0, 3.2, (0, 0, 0), (0, 0, 0), .28)
    p.feet[:, FL] = tap
    p.claw[:, FL] = 14 * bump(t, 2.80, .14)
    return p


def _gait(t, T, phases, duty, travel, height, centre):
    """Feet of a cyclic gait. Swing meets the ground at ground speed, so nothing skids."""
    feet, lift, load = np.zeros((len(t), 3, 3)), np.zeros((len(t), 3)), np.zeros((len(t), 3))
    for i in range(3):
        ph = (t / T - phases[i]) % 1                        # 0 = touchdown
        stance = ph < duty
        s = np.clip((ph - duty) / (1 - duty), 0, 1)
        m = -travel * (1 - duty) / duty
        a, b = -travel / 2, travel / 2
        swing = (2 * s ** 3 - 3 * s ** 2 + 1) * a + (s ** 3 - 2 * s ** 2 + s) * m + (-2 * s ** 3 + 3 * s ** 2) * b + (s ** 3 - s ** 2) * m
        feet[:, i, 1] = np.where(stance, b - travel * ph / duty, swing) + centre[i]
        lift[:, i] = np.where(stance, 0, np.sin(np.pi * s ** .80) ** 1.35)
        feet[:, i, 2] = height * lift[:, i]
        load[:, i] = np.where(stance, np.sin(np.pi * np.clip(ph / duty, 0, 1)) ** .7, 0)
    return feet, lift, load


WALK = dict(T=1.0, duty=.64, travel=4.4)
SPRINT = dict(T=.5, duty=.35, travel=4.6)


def walk(t):
    """Rolling tripod walk. Weight pours over whichever two legs are down."""
    p, T = Pose(t), WALK['T']
    f, lift, load = _gait(t, T, (0, 1 / 3, 2 / 3), WALK['duty'], WALK['travel'], 1.45, (.35, .25, .35))
    p.feet = f - .25 * OUT * (1 - 0)
    w = TAU * t / T
    shift = -(lift[:, :, None] * OUT[None]).sum(1)
    p.pos[:, 0] = .42 * shift[:, 0]; p.pos[:, 1] = .22 * shift[:, 1] + .05 * np.sin(3 * w)
    p.pos[:, 2] = -.48 - .13 * np.cos(3 * w - TAU * 3 * .085)
    p.pitch = -5 + 2.2 * shift[:, 1] + 1.0 * np.sin(3 * w - .6)
    p.roll = 3.4 * shift[:, 0]; p.yaw = 3.2 * np.sin(w + .5)
    p.hpitch = -9 - .7 * (p.pitch + 5) + 1.4 * np.sin(3 * w - 1.6)
    p.hroll = -.75 * p.roll; p.hyaw = -.8 * p.yaw + 2.0 * np.sin(w - 1.0)
    for i in range(3):
        p.open[:, i] = 5 + 2.5 * np.sin(3 * w - 1.2 - .5 * i); p.curl[:, i] = 2 + 3 * np.sin(3 * w - 2.0 - .5 * i)
    p.maw = .05 * np.sin(3 * w - 1)
    p.ankle = 12 * lift; p.claw = 20 * lift
    return p


def sprint(t):
    """Bounding run: both front legs catch, the back leg kicks, two moments off the ground."""
    p, T = Pose(t), SPRINT['T']
    f, lift, load = _gait(t, T, (.06, .54, -.05), SPRINT['duty'], SPRINT['travel'], 2.5, (.9, 1.35, .9))
    f[:, FR, 0] -= .8; f[:, FL, 0] += .8
    f += 1.5 * lift[:, :, None] * OUT[None]                 # swing wide so the legs clear each other
    p.feet = f
    w = TAU * t / T
    ph = lambda c: w - TAU * c
    p.pos[:, 0] = .10 * np.sin(w); p.pos[:, 1] = .30 * np.sin(2 * ph(.05))
    p.pos[:, 2] = -.75 - .30 * np.cos(2 * ph(.20)) - .10 * np.cos(ph(.70))
    p.pitch = -16 + 9.5 * np.cos(ph(.88)); p.roll = 2.0 * np.sin(w + .4); p.yaw = 2.2 * np.sin(w)
    p.hpitch = -15 - .75 * (p.pitch + 16) + 2 * np.cos(2 * ph(.30)); p.hroll = -.7 * p.roll; p.hyaw = -.8 * p.yaw
    for i, (o, c) in enumerate(((0, -1), (3, 1), (3, 1))):   # clamped shut, rear ones tugged by the wind
        p.open[:, i] = o + 2 * np.sin(2 * w - 1.4 - .8 * i); p.curl[:, i] = c + 3 * np.sin(2 * w - 2.3 - .8 * i)
    p.ankle = 10 * lift; p.claw = 22 * lift
    return p


def latch(t):
    """Crouch, spring, tuck, then claws spread and slam into the wall. The game turns the model
    onto the wall between the Launch and Impact markers; here 'ground' is whatever is underfoot."""
    p = Pose(t)
    p.pos[:, 2] = curve(t, (0, -.12), (.28, -1.75), (.31, -1.75), (.42, .95), (.60, 1.35), (.78, .35), (.87, -1.95), (1.02, -1.25), (1.16, -1.5), (1.45, -.8), (1.9, -.12))
    p.pos[:, 1] = curve(t, (0, 0), (.28, -.55), (.42, .55), (.62, .2), (.87, .15), (1.2, 0), (1.9, 0))
    p.pitch = curve(t, (0, 0), (.28, -7), (.42, 17), (.62, 9), (.80, -3), (.88, -6), (1.05, 2.5), (1.4, 0), (1.9, 0))
    p.hpitch = curve(t, (0, -1.5), (.28, 9), (.45, -12), (.80, -4), (.92, -15), (1.10, 5), (1.4, -4), (1.9, -1.5))
    p.hyaw = curve(t, (0, 0), (1.1, 0), (1.32, -14), (1.55, 10), (1.9, 0))
    o = curve(t, (0, 7), (.28, -1), (.45, 24), (.66, 30), (.80, 18), (.90, 40), (1.06, 4), (1.3, 10), (1.9, 7))
    p.petals(o, curve(t, (0, 3), (.28, -2), (.47, 14), (.80, 16), (.94, 22), (1.12, 0), (1.9, 3)))
    p.maw = curve(t, (0, 0), (.28, -.2), (.5, .25), (.90, .35), (1.1, 0), (1.9, 0))
    for i, (lag, home) in enumerate(((0, 1.18), (.05, 1.62), (.025, 1.40))):
        o_ = OUT[i]
        k = lambda time, r, z, y=0: (time, *(o_ * r + [0, y, z]))
        air = path(t, k(0, 0, 0), k(.20, 0, 0), k(.36 + lag, 0, 0), k(.47 + lag, -.9, 1.3), k(.57 + lag, -1.5, 2.6, .3), k(.70 + lag * .5, .9, 2.0), k(.80 + lag * .5, 1.25, .35), k(.83 + lag * .5, 1.1, 0), k(.92, 1.2, 0), k(2.5, 1.2, 0))
        p.feet[:, i] = np.where((t < home)[:, None], air, step(t, home, home + .26, o_ * 1.2, (0, 0, 0), .7))
        p.claw[:, i] = curve(t, (0, 0), (.36, 0), (.55, 34), (.72, -26), (.82, 8), (.95, 14), (1.2, 10), (home + .13, 22), (home + .27, 0), (2.2, 0))
        p.ankle[:, i] = curve(t, (0, 0), (.36, 0), (.55, 26), (.74, -14), (.9, 6), (1.3, 0), (2.2, 0))
    return p


def attack1(t):
    """Inhale, burst open and roar with the weak point showing, coil, pounce, bite."""
    p = Pose(t)
    roar = smooth(.46, .60, t) * (1 - smooth(1.45, 1.72, t))
    p.pos[:, 2] = curve(t, (0, -.12), (.32, -.85), (.38, -.85), (.54, .62), (.80, .38), (1.55, .30), (1.98, -1.75), (2.05, -1.75), (2.19, .75), (2.42, 1.45), (2.62, .1), (2.74, -1.75), (2.92, -1.15), (3.05, -1.25), (3.7, -.12))
    p.pos[:, 1] = curve(t, (0, 0), (.34, -.65), (.54, .45), (1.55, .50), (2.0, -1.45), (2.19, .70), (2.45, .80), (2.74, 1.15), (2.95, .75), (3.7, 0))
    p.pitch = curve(t, (0, 0), (.34, 9), (.54, -15), (.72, -11), (1.55, -13), (2.0, 8), (2.17, 24), (2.42, 5), (2.68, -21), (2.80, -17), (3.1, -5), (3.7, 0))
    p.hpitch = curve(t, (0, -1.5), (.34, 14), (.52, -27), (.70, -21), (1.55, -25), (2.0, 4), (2.2, -3), (2.45, -21), (2.70, -27), (2.86, -6), (3.05, -12), (3.7, -1.5))
    sweep = curve(t, (0, 0), (.55, 0), (.90, -11), (1.40, 11), (1.75, 0), (3.7, 0))
    p.hyaw = sweep + roar * 2.4 * noise(t, 1, 7.1, 10.3); p.yaw = .35 * sweep
    p.hroll = roar * 2.6 * noise(t, 2, 6.3, 9.7) - .3 * sweep; p.roll = roar * .7 * noise(t, 3, 7.7, 11)
    p.pos[:, 0] = roar * .045 * noise(t, 4, 8.3, 12.1); p.hpitch += roar * 2.0 * noise(t, 5, 5.2, 8.9)
    o = curve(t, (0, 7), (.34, -2), (.39, -2), (.50, 80), (.60, 64), (1.52, 60), (1.98, 34), (2.18, 44), (2.44, 78), (2.68, 74), (2.76, -1), (2.95, 5), (3.7, 7))
    c = curve(t, (0, 3), (.34, -4), (.42, -3), (.55, 34), (.68, 16), (1.52, 14), (2.0, 2), (2.22, 16), (2.48, 30), (2.68, 20), (2.80, -5), (3.0, 3), (3.7, 3))
    p.petals(o, c, front=.86)
    for i in range(3):
        p.open[:, i] += roar * 3.4 * np.sin(TAU * 11.5 * t + 2.1 * i); p.curl[:, i] += roar * 6 * np.sin(TAU * 11.5 * t + 2.1 * i - .9)
    p.maw = curve(t, (0, 0), (.36, -.28), (.52, .80), (1.52, .62), (2.0, .05), (2.45, .85), (2.72, .95), (2.88, .1), (3.7, 0)) + roar * .10 * np.sin(TAU * 8 * t)
    wide = {FR: np.array([.55, .35, 0]), FL: np.array([-.55, .35, 0])}
    for i, sx, (s0, s1), lag, home in ((FR, 1, (.60, .86), 0, 2.98), (FL, -1, (.98, 1.24), .035, 3.14)):
        w_ = wide[i]
        stomp = step(t, s0, s1, (0, 0, 0), w_, 1.7)
        hit = np.array([-1.1 * sx, 3.1, 0])
        fly = path(t, (1.6, *w_), (1.9, *w_), (2.09 + lag, *w_), (2.20 + lag, .9 * sx, 1.4, 3.2), (2.36 + lag, .7 * sx, 2.4, 6.6), (2.50 + lag, .1 * sx, 3.7, 6.0), (2.64 + lag, -.9 * sx, 3.35, .9), (2.69 + lag, *hit), (2.80, *hit), (4, *hit))
        p.feet[:, i] = np.where((t < 1.8)[:, None], stomp, np.where((t < home)[:, None], fly, step(t, home, home + .28, hit, (0, 0, 0), 1.0)))
        p.claw[:, i] = curve(t, (0, 0), (s0, 0), ((s0 + s1) / 2, 22), (s1, 0), (2.08, 0), (2.34, -34), (2.50, -30), (2.68, 14), (2.9, 16), (home + .14, 24), (home + .30, 0), (4, 0))
        p.ankle[:, i] = curve(t, (0, 0), (2.08, 0), (2.36, -20), (2.66, 10), (3.0, 4), (3.6, 0))
    b1 = np.array([0, .9, 0])
    fly = path(t, (0, 0, 0, 0), (1.9, 0, 0, 0), (2.15, 0, 0, 0), (2.26, 0, -.2, 1.0), (2.45, 0, 1.2, 2.3), (2.62, 0, 1.4, 1.0), (2.71, *b1), (2.80, *b1), (4, *b1))
    p.feet[:, BK] = np.where((t < 3.30)[:, None], fly, step(t, 3.30, 3.56, b1, (0, 0, 0), .7))
    p.claw[:, BK] = curve(t, (0, 0), (2.12, 0), (2.42, 36), (2.70, 4), (3.30, 0), (3.43, 18), (3.57, 0), (4, 0))
    return p


def attack2(t):
    """Right claw: cocked high over the shoulder, then a diagonal slash that buries in the ground."""
    p = Pose(t)
    p.pos[:, 0] = curve(t, (0, 0), (.30, -.75), (.44, -.80), (.62, .10), (.80, .05), (1.4, 0))
    p.pos[:, 1] = curve(t, (0, 0), (.30, -.55), (.44, -.60), (.61, 1.05), (.80, .90), (1.4, 0))
    p.pos[:, 2] = curve(t, (0, -.12), (.14, -.42), (.36, .28), (.46, .28), (.62, -1.0), (.80, -.80), (1.4, -.12))
    p.yaw = curve(t, (0, 0), (.32, -15), (.45, -17), (.61, 17), (.72, 19), (1.4, 0))
    p.pitch = curve(t, (0, 0), (.32, 9), (.45, 10), (.62, -13), (.80, -10), (1.4, 0))
    p.roll = curve(t, (0, 0), (.32, -9), (.45, -10), (.62, 6), (.85, 4), (1.4, 0))
    p.hyaw = curve(t, (0, 0), (.32, 11), (.45, 13), (.66, -12), (.85, -8), (1.4, 0))
    p.hpitch = curve(t, (0, -1.5), (.30, -9), (.45, -11), (.62, 2), (.74, -7), (1.4, -1.5)); p.hroll = -.5 * p.roll
    p.petals(curve(t, (0, 7), (.16, 1), (.36, 25), (.46, 27), (.60, 6), (.68, 15), (.85, 6), (1.4, 7)),
             curve(t, (0, 3), (.18, -1), (.38, 14), (.48, 15), (.62, -3), (.72, 10), (1.4, 3)))
    p.maw = curve(t, (0, 0), (.38, .30), (.47, .32), (.65, 0), (1.4, 0))
    p.feet[:, FR] = path(t, (0, 0, 0, 0), (.05, 0, 0, 0), (.14, .5, -.1, 2.0), (.25, .7, -.5, 6.6), (.35, .1, -1.1, 9.4), (.44, -.3, -1.4, 10.1), (.50, -.4, .6, 9.9), (.555, -1.2, 3.6, 7.0), (.595, -2.4, 4.7, 3.0), (.63, -3.2, 4.3, 0), (.70, -3.25, 4.1, 0),
                         (.78, -3.2, 3.9, 0), (.90, -2.6, 3.0, .6), (1.04, -1.0, 1.4, 1.35), (1.17, -.1, .2, .45), (1.23, 0, 0, 0), (1.6, 0, 0, 0))
    p.claw[:, FR] = curve(t, (0, 0), (.14, 22), (.36, -26), (.47, -34), (.60, 26), (.72, 18), (.92, 26), (1.23, 0), (1.6, 0))
    p.ankle[:, FR] = curve(t, (0, 0), (.36, -16), (.47, -20), (.62, 16), (.9, 10), (1.23, 0), (1.6, 0))
    return p


def attack3(t):
    """Rears up on the back leg and drives both claws down, then drags them together."""
    p = Pose(t)
    p.pos[:, 1] = curve(t, (0, 0), (.16, .15), (.44, -1.25), (.56, -1.30), (.74, 1.15), (1.0, .85), (1.75, 0))
    p.pos[:, 2] = curve(t, (0, -.12), (.18, -.95), (.46, .85), (.57, .90), (.74, -1.45), (.88, -1.05), (1.0, -1.15), (1.75, -.12))
    p.pitch = curve(t, (0, 0), (.18, -7), (.46, 25), (.57, 27), (.74, -19), (.90, -14), (1.75, 0))
    p.hpitch = curve(t, (0, -1.5), (.18, 6), (.46, -22), (.57, -25), (.74, 8), (.88, -9), (1.75, -1.5))
    p.hyaw = 7 * bump(t, 1.15, .16) - 6 * bump(t, 1.42, .14); p.roll = 1.6 * np.sin(TAU * 1.4 * t) * bump(t, .5, .2)
    p.petals(curve(t, (0, 7), (.20, -1), (.42, 44), (.57, 40), (.72, 4), (.80, 20), (1.0, 5), (1.75, 7)),
             curve(t, (0, 3), (.20, -3), (.44, 24), (.57, 17), (.74, -4), (.84, 13), (1.05, 2), (1.75, 3)), front=.8)
    p.maw = curve(t, (0, 0), (.20, -.15), (.46, .5), (.57, .5), (.76, 0), (1.75, 0))
    for i, s, lag, home in ((FR, 1, 0, 1.10), (FL, -1, .035, 1.24)):
        end = np.array([-2.75 * s, 3.0, 0])
        a = path(t, (0, 0, 0, 0), (.15 + lag, 0, 0, 0), (.26 + lag, .5 * s, .1, 2.0), (.37 + lag, .8 * s, .1, 6.6), (.48 + lag, .2 * s, -.5, 9.9), (.57 + lag, 0, -.6, 10.4), (.62 + lag, -.1 * s, 1.4, 9.8), (.675 + lag, -.7 * s, 3.9, 6.0), (.72 + lag, -1.4 * s, 4.3, 2.2),
                 (.75 + lag, -1.7 * s, 3.6, 0), (.84 + lag, -1.75 * s, 3.55, 0), (1.02, *end), (2.4, *end))
        a[t > .75 + lag, 2] = 0
        p.feet[:, i] = np.where((t < home)[:, None], a, step(t, home, home + .32, end, (0, 0, 0), 1.25))
        p.claw[:, i] = curve(t, (0, 0), (.15, 0), (.28, 20), (.50, -34), (.59, -36), (.74, 24), (.95, 20), (home + .16, 28), (home + .33, 0), (2.2, 0))
        p.ankle[:, i] = curve(t, (0, 0), (.15, 0), (.50, -22), (.75, 14), (1.1, 6), (home + .33, 0), (2.2, 0))
    under = np.array([0, 1.25, 0])
    p.feet[:, BK] = np.where((t < 1)[:, None], step(t, .02, .19, (0, 0, 0), under, .55), step(t, 1.38, 1.64, under, (0, 0, 0), .6))
    return p


CURL, CURL_Z, CURL_A = 3.2, .4, -10                        # how far the legs fold in at the end


def death(t):
    """Thrown back by the hit, staggers, a leg slides out, it drops and the legs curl in."""
    p = Pose(t)
    pain = smooth(.03, .14, t) * (1 - smooth(.85, 1.15, t))
    p.pos[:, 0] = curve(t, (0, 0), (.12, .15), (.45, .35), (.80, -.75), (1.10, -.25), (1.46, .75), (1.62, .85), (3.6, .9)) + pain * .05 * noise(t, 8, 9, 13)
    p.pos[:, 1] = curve(t, (0, 0), (.11, -1.05), (.42, -.35), (.80, .25), (1.46, .35), (3.6, .35))
    p.pos[:, 2] = curve(t, (0, -.12), (.11, .22), (.42, -.85), (.62, -.55), (.88, -1.35), (1.02, -1.25), (1.18, -1.65), (1.34, -2.75), (1.43, -3.52), (1.53, -3.27), (1.65, -3.52), (1.73, -3.45), (1.82, -3.52), (3.6, -3.55))
    p.pitch = curve(t, (0, 0), (.11, 17), (.42, -8), (.70, 3), (1.05, -5), (1.45, -9), (1.58, -5), (1.75, -7), (3.6, -7))
    p.roll = curve(t, (0, 0), (.11, 3), (.45, 6), (.84, -13), (1.10, -4), (1.44, 19), (1.56, 14), (1.72, 17), (3.6, 17))
    p.yaw = curve(t, (0, 0), (.45, 5), (.84, 11), (1.44, -6), (1.7, -8), (3.6, -8))
    p.hpitch = curve(t, (0, -1.5), (.12, 21), (.40, -10), (.72, 13), (1.05, -8), (1.42, 5), (1.60, -13), (1.78, -7), (1.92, -9), (3.6, -9))
    p.hroll = curve(t, (0, 0), (.14, -7), (.50, 9), (.86, -15), (1.15, 5), (1.45, 4), (1.62, 24), (1.76, 17), (1.90, 20), (3.6, 20)) + pain * 2.5 * noise(t, 6, 6.6, 9.4)
    p.hyaw = pain * 5 * noise(t, 7, 3.1, 5.3)
    o = curve(t, (0, 7), (.10, 72), (.24, 58), (.48, 30), (.66, 62), (.95, 34), (1.15, 26), (1.44, 20), (1.66, 62), (1.80, 52), (2.0, 58), (3.6, 60))
    p.petals(o, curve(t, (0, 3), (.13, 30), (.30, 14), (.52, 4), (.72, 22), (1.1, 8), (1.46, 4), (1.72, 30), (1.88, 18), (2.05, 22), (3.6, 22)))
    for i in range(3):
        p.open[:, i] += pain * 3.5 * np.sin(TAU * 10 * t + 2.1 * i)
        p.open[:, i] += 7 * bump(t, 2.28 + .07 * i, .05) + 4 * bump(t, 2.80 - .05 * i, .05)       # last twitches
    p.maw = curve(t, (0, 0), (.12, .65), (.45, .30), (.70, .55), (1.1, .1), (1.45, .2), (1.65, -.1), (3.6, -.25))
    p.limp = smooth(1.2, 1.6, t)
    drop = 1.40
    for i, first, r_out, curl_at in ((FL, (.46, .80), 1.5, 2.02), (FR, (.86, 1.06), .55, 1.86), (BK, (.12, .34), .75, 2.14)):
        o_ = OUT[i]
        lift = {FL: .10, FR: .8, BK: .55}[i]
        a = step(t, *first, (0, 0, 0), o_ * r_out, lift)
        a = np.where((t < 1.15)[:, None], a, o_ * (r_out + (1.55 - r_out) * smooth(1.15, 1.46, t))[:, None])
        k = smooth(curl_at, curl_at + 1.05, t)
        a = a - o_ * (CURL * k)[:, None]
        a[:, 2] += .75 * np.sin(np.pi * k) ** 1.2 + CURL_Z * k
        a[:, 2] += .30 * bump(t, 2.36 + .11 * i, .045) + .20 * bump(t, 2.95 - .09 * i, .04)
        p.feet[:, i] = a
        p.claw[:, i] = 30 * k + 10 * bump(t, 2.36 + .11 * i, .05); p.ankle[:, i] = CURL_A * k
    return p


CLIPS = {   # name: (function, length, loops, markers, priority)
    'Idle': (idle, 5.0, True, {}, 'Idle'),
    'Walk': (walk, WALK['T'], True, {'FootFrontRight': 0, 'FootBack': 1 / 3, 'FootFrontLeft': 2 / 3}, 'Movement'),
    'Sprint': (sprint, SPRINT['T'], True, {'FootFrontRight': .03, 'FootBack': .27, 'FootFrontLeft': .475}, 'Movement'),
    'Latch': (latch, 1.9, False, {'Launch': .40, 'Impact': .84}, 'Action'),
    'Attack1': (attack1, 3.7, False, {'WeakPointOpen': .45, 'Roar': .50, 'Launch': 2.10, 'Hit': 2.70, 'WeakPointClosed': 2.75}, 'Action2'),
    'Attack2': (attack2, 1.4, False, {'Swing': .47, 'Hit': .60}, 'Action'),
    'Attack3': (attack3, 1.75, False, {'Swing': .59, 'Hit': .74}, 'Action'),
    'Death': (death, 3.6, False, {'Fall': 1.18, 'BodyHitGround': 1.43, 'Dead': 3.5}, 'Action4'),
}
SPEED = {'Walk': WALK['travel'] / (WALK['T'] * WALK['duty']), 'Sprint': SPRINT['travel'] / (SPRINT['T'] * SPRINT['duty'])}


# --- secondary motion -----------------------------------------------------------------------
def rot(axis, a):
    """Rotation matrices (n,4,4) about a fixed axis, a in radians."""
    a = np.atleast_1d(a); c, s = np.cos(a), np.sin(a); x, y, z = axis; C = 1 - c
    M = np.zeros((len(a), 4, 4)); M[:, 3, 3] = 1
    M[:, 0] = np.stack([c + x * x * C, x * y * C - z * s, x * z * C + y * s, 0 * c], 1)
    M[:, 1] = np.stack([y * x * C + z * s, c + y * y * C, y * z * C - x * s, 0 * c], 1)
    M[:, 2] = np.stack([z * x * C - y * s, z * y * C + x * s, c + z * z * C, 0 * c], 1)
    return M


def move(v):
    v = np.atleast_2d(v); M = np.tile(np.eye(4), (len(v), 1, 1)); M[:, :3, 3] = v
    return M


def spring(drive, f, zeta, dt, loops, sub=4):
    """Damped spring response to an acceleration signal (n,k). Loops settle into a cycle."""
    w = TAU * f; x = np.zeros(drive.shape[1]); v = x.copy(); out = np.zeros_like(drive); h = dt / sub
    for lap in range(6 if loops else 1):
        for i in range(len(drive)):
            out[i] = x
            for _ in range(sub):
                v = v + h * (-w * w * x - 2 * zeta * w * v + drive[i]); x = x + h * v
    return out


def accel(p, dt, loops):
    if loops:
        return (np.roll(p, -1, 0) - 2 * p + np.roll(p, 1, 0)) / dt ** 2
    q = np.concatenate([p[:1], p, p[-1:]])
    return (q[2:] - 2 * q[1:-1] + q[:-2]) / dt ** 2


class Rig:
    """Numpy copy of the skeleton, enough for IK and for skinning the mesh in checks."""

    def __init__(self, rest, parent, length):
        self.rest, self.parent = rest, parent
        self.order = list(rest)
        self.rel = {n: (np.linalg.inv(rest[parent[n]]) @ rest[n] if parent[n] else rest[n]) for n in rest}
        self.length = length
        self.legs = []
        for name, _ in g.LEGS:
            nm = [f'Leg_{name}_{s}' for s in ('Thigh', 'Shin', 'Ankle', 'Claw')]
            tip = np.array([0, length[nm[3]], 0, 1.])
            self.legs.append(dict(names=nm, tip=tip, home=(rest[nm[3]] @ tip)[:3], up=np.linalg.inv(rest[nm[0]])[:3, :3] @ [0, 0, 1.]))

    def fk(self, basis, n):
        W = {}
        for b in self.order:
            m = self.rel[b] if self.parent[b] is None else W[self.parent[b]] @ self.rel[b]
            W[b] = (m @ basis[b]) if b in basis else np.broadcast_to(m, (n, 4, 4))
        return W


def _r1(axis, a):
    return rot(axis, a)[0]


X = (1., 0, 0)


def solve_leg(rig, leg, target, body, ankle, claw, loops):
    L = rig.legs[leg]; nm = L['names']; n = len(target)
    A, B, C, D = (rig.rel[k] for k in nm)
    q = np.zeros(4); Q = np.zeros((n, 5)); err = np.zeros(n)
    up = L['up']
    cl = -np.radians(claw); an = -np.radians(ankle)        # hinge X is positive outwards

    def tip(q, M, c):
        hock = M @ _r1(up, q[0]) @ _r1(X, q[1]) @ B @ _r1(X, q[2]) @ C
        foot = hock @ _r1(X, q[3])
        p = foot @ (D @ (_r1(X, c) @ L['tip']))
        return p[:3], np.maximum(0, [.62 - hock[2, 3], .50 - (foot @ D[:, 3])[2]])   # joints sunk into the floor

    for lap in range(2 if loops else 1):                    # the second lap closes a cycle
        for i in range(n):
            M = body[i] @ A
            want = L['home'] + target[i]
            def f(z):
                p, sunk = tip(z, M, cl[i])
                return np.r_[(p - want) * 40, sunk * 14, z[0] * .10, z[1] * .15, z[2] * .15, (z[3] - an[i]) * .9]
            q = least_squares(f, q, method='lm', xtol=1e-7, ftol=1e-7).x
            Q[i] = [*q, cl[i]]; err[i] = np.linalg.norm(tip(q, M, cl[i])[0] - want)
    return Q, err


def bake(rig, name, mesh=None):
    """Returns {bone: (n,4,4) local offsets from rest}, plus diagnostics."""
    fn, T, loops, markers, prio = CLIPS[name]
    n = int(round(T * FPS)); dt = 1 / FPS
    t = np.arange(n if loops else n + 1) * dt
    p = fn(t)
    cnt = len(t)
    cb, ch = rig.rest['Body'][:3, 3], rig.rest['Bulb'][:3, 3]

    def body_matrix(p):
        return move(p.pos) @ move(cb) @ rot((0, 0, 1), np.radians(p.yaw)) @ rot((1, 0, 0), np.radians(p.pitch)) @ rot((0, 1, 0), np.radians(p.roll)) @ move(-cb)

    W = body_matrix(p)
    # head: a heavy weight on a springy neck
    centre = np.array([0, 0, 7.0, 1.])
    a = accel((W @ centre)[:, :3], dt, loops); a = a / (1 + np.linalg.norm(a, axis=1, keepdims=True) / 160)
    R = W[:, :3, :3]; loc = np.einsum('nji,nj->ni', R, a)
    s = spring(np.stack([loc[:, 1], -loc[:, 0]], 1) / 7.5, 2.3, .38, dt, loops)
    hp, hr = np.radians(p.hpitch) + s[:, 0], np.radians(p.hroll) + s[:, 1]
    H = move(ch) @ rot((0, 0, 1), np.radians(p.hyaw)) @ rot((1, 0, 0), hp) @ rot((0, 1, 0), hr) @ move(-ch)
    WH = W @ H
    # petals: three springy segments each
    seg = np.zeros((cnt, 3, 3))
    for i in range(3):
        th = np.radians(p.open[:, i]); d = P_OUT[i]
        tipdir = np.cos(th)[:, None] * d - np.sin(th)[:, None] * np.array([0, 0, 1.])
        mid = np.concatenate([ch + d * 1.2 + [0, 0, 2.2], [1.]])
        a = accel((WH @ mid)[:, :3], dt, loops); a = a / (1 + np.linalg.norm(a, axis=1, keepdims=True) / 200)
        f = -np.einsum('ni,ni->n', np.einsum('nij,nj->ni', WH[:, :3, :3], tipdir), a)[:, None]
        for j, (fr, ze, gain) in enumerate(((2.9, .30, .22), (3.7, .24, .20), (4.6, .20, .22))):
            seg[:, i, j] = np.degrees(spring(f * gain, fr, ze, dt, loops)[:, 0])
        seg[:, i, 0] += p.open[:, i]; seg[:, i, 1] += p.curl[:, i]; seg[:, i, 2] += .7 * p.curl[:, i]
    lo = np.array([-3., -5., -6.]); k = 2.5                  # soft stop: closed petals press, never cross
    seg = lo + k * np.logaddexp(0, (seg - lo) / k)
    seg = np.minimum(seg, [88, 48, 42])

    basis = {}
    def local(bone, M):                                     # model-space offset -> bone-local
        r = rig.rest[bone]; return np.linalg.inv(r) @ M @ r
    basis['Body'] = local('Body', W)
    basis['Bulb'] = local('Bulb', H)
    basis['Maw'] = move(np.stack([0 * t, p.maw, 0 * t], 1))
    err = np.zeros((cnt, 3))
    for i in range(3):
        Q, err[:, i] = solve_leg(rig, i, p.feet[:, i], W @ rig.rest['Body'], p.ankle[:, i], p.claw[:, i], loops)
        nm = rig.legs[i]['names']
        basis[nm[0]] = rot(rig.legs[i]['up'], Q[:, 0]) @ rot(X, Q[:, 1])
        for j in (1, 2, 3):
            basis[nm[j]] = rot(X, Q[:, j + 1])

    def petals(seg):
        for i, (pn, _) in enumerate(g.PETALS):
            for j in range(3):
                basis[f'Petal_{pn}_{j + 1}'] = rot(X, np.radians(seg[:, i, j]))
    petals(seg)
    if p.limp.any() and mesh is not None:                   # rest limp petals on the floor
        for i, (pn, _) in enumerate(g.PETALS):
            idx = mesh['petal'][pn]
            for _ in range(24):
                z = skin(rig, basis, cnt, mesh, idx)[:, :, 2].min(1)
                low = np.clip(-z + .02, 0, None) * (p.limp > 0)
                if low.max() < .03:
                    break
                k = np.convolve(np.pad(low, 3, mode='edge'), np.ones(7) / 7, 'valid')
                seg[:, i, 0] -= 9 * np.maximum(low, k)
                seg[:, i, 1] -= 3 * np.maximum(low, k)
                petals(seg)
    diag = dict(err=err.max(), t=t, feet=p.feet, loops=loops)
    if loops:                                               # repeat the first pose so the loop closes
        basis = {b: np.concatenate([m, m[:1]]) for b, m in basis.items()}
    return basis, diag


def skin(rig, basis, n, mesh, idx=None):
    W = rig.fk(basis, n)
    v = mesh['v'] if idx is None else mesh['v'][idx]; w = mesh['w'] if idx is None else mesh['w'][idx]
    h = np.c_[v, np.ones(len(v))]; out = np.zeros((n, len(v), 3))
    for j, b in enumerate(mesh['bones']):
        m = w[:, j] > 0
        if m.any():
            out[:, m] += np.einsum('nij,kj->nki', (W[b] @ np.linalg.inv(rig.rest[b]))[:, :3], h[m]) * w[m, j][None, :, None]
    return out


# --- Blender side ---------------------------------------------------------------------------
def from_blender(rig_ob, ob):
    bones = rig_ob.data.bones
    order = []
    def walk_(b):
        order.append(b)
        for c in b.children:
            walk_(c)
    walk_(bones['Root'])
    rig = Rig({b.name: np.array(b.matrix_local) for b in order}, {b.name: b.parent.name if b.parent else None for b in order}, {b.name: b.length for b in order})
    me = ob.data; names = [vg.name for vg in ob.vertex_groups]
    v = np.empty(len(me.vertices) * 3, 'f'); me.vertices.foreach_get('co', v)
    w = np.zeros((len(me.vertices), len(names)))
    for x in me.vertices:
        for e in x.groups:
            w[x.index, e.group] = e.weight
    mesh = dict(v=v.reshape(-1, 3).astype(float), w=w, bones=names)
    mesh['petal'] = {pn: np.nonzero(w[:, [names.index(f'Petal_{pn}_{j}') for j in (1, 2, 3)]].sum(1) > .5)[0] for pn, _ in g.PETALS}
    return rig, mesh


def report(name, rig, mesh, basis, d):
    n = len(next(iter(basis.values())))
    P = skin(rig, basis, n, mesh)
    low = P[:, :, 2].min(1)
    spin = 0
    for b, m in basis.items():
        c = (np.einsum('nij,nij->n', m[1:, :3, :3], m[:-1, :3, :3]) - 1) / 2
        spin = max(spin, np.degrees(np.arccos(np.clip(c, -1, 1))).max())
    k = P[low.argmin(), :, 2].argmin(); worst = mesh['bones'][mesh['w'][k].argmax()]
    print(f"clip {name:8s} {n:4d} keys  foot error {d['err']:.3f}  lowest point {low.min():+.2f} at {low.argmin() / FPS:.2f}s ({worst})  max turn {spin:.0f} deg/frame")


def add_clips(rig_ob, ob, only=None):
    """Bakes every clip to a Blender action and returns {name: basis} for the Roblox export."""
    import bpy
    from mathutils import Matrix
    sc = bpy.context.scene; sc.render.fps = FPS
    rig, mesh = from_blender(rig_ob, ob)
    rig_ob.animation_data_create()
    out = {}
    for b in rig_ob.pose.bones:
        b.rotation_mode = 'QUATERNION'
    for name in only or CLIPS:
        basis, d = bake(rig, name, mesh)
        report(name, rig, mesh, basis, d)
        out[name] = basis
        act = bpy.data.actions.new(name); act.use_fake_user = True; rig_ob.animation_data.action = act
        for b in rig.order:
            if b == 'Root':
                continue
            pb = rig_ob.pose.bones[b]; last = None
            for f, m in enumerate(basis[b]):
                M = Matrix(m.tolist()); q = M.to_quaternion()
                if last is not None and q.dot(last) < 0:
                    q.negate()
                last = q
                pb.rotation_quaternion = q; pb.keyframe_insert('rotation_quaternion', frame=f)
                if b in ('Body', 'Maw'):
                    pb.location = M.to_translation(); pb.keyframe_insert('location', frame=f)
    rig_ob.animation_data.action = None
    return out, rig
