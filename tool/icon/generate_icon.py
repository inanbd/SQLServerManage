"""Generates the QueryKite icon SVGs: a kite drawn as a data grid
(orange header row, banded rows) on a string with two bows.

Regenerate the icons (from app/):

    cd assets/icon
    python3 ../../../tool/icon/generate_icon.py
    node ../../../tool/icon/render.js icon icon_foreground icon_monochrome \
        icon_background icon_desktop
    convert icon_background.png -resize 432x432 icon_background.png
    # flutter_launcher_icons insets the adaptive layers by 16%, so keep the
    # centre 68% of the 108dp canvas:
    for f in icon_foreground icon_monochrome; do
      convert $f.png -crop 696x696+164+164 +repage $f.png; done
    cd ../.. && dart run flutter_launcher_icons

icon.svg is the full-bleed icon (iOS, Android before 8.0), icon_foreground
and icon_background make the Android adaptive icon, icon_monochrome is the
Android 13 themed icon and icon_desktop is the rounded tile for macOS and
Windows.
"""
import math

HEADER, ROW_A, ROW_B, FRAME = '#FF7A1A', '#FFC34D', '#FFE49A', '#FFFFFF'
SKY_TOP, SKY_BOTTOM = '#0A2F7A', '#1C9AD6'
ANGLE = math.radians(-14)

def rot(p):
    return (p[0]*math.cos(ANGLE) - p[1]*math.sin(ANGLE), p[0]*math.sin(ANGLE) + p[1]*math.cos(ANGLE))

def lerp(a, b, t):
    return (a[0] + (b[0]-a[0])*t, a[1] + (b[1]-a[1])*t)

T, R, B, L = (0, -1.0), (0.74, -0.28), (0, 1.12), (-0.74, -0.28)

def P(u, v):  # bilinear patch over the kite: (0,0)=T (1,0)=R (1,1)=B (0,1)=L
    return lerp(lerp(T, R, u), lerp(L, B, u), v)

# String: an S-curve from the bottom tip that leaves the picture.
S0, S1, S2, S3 = B, (-0.10, 1.50), (0.55, 1.70), (0.0, 2.10)
S4, S5, S6 = (-0.45, 2.45), (0.35, 2.9), (0.1, 3.6)

def bez(p0, p1, p2, p3, t):
    mt = 1 - t
    return tuple(mt**3*p0[i] + 3*mt*mt*t*p1[i] + 3*mt*t*t*p2[i] + t**3*p3[i] for i in range(2))

BOWS = [(bez(S0, S1, S2, S3, 0.42), HEADER), (bez(S0, S1, S2, S3, 0.86), ROW_A)]
BW, BH = 0.16, 0.09

def cells(mono):
    out, gap, n = [], 0.045, 3
    for j in range(n):
        for i in range(n):
            cs = [P(i/n, j/n), P((i+1)/n, j/n), P((i+1)/n, (j+1)/n), P(i/n, (j+1)/n)]
            c = (sum(p[0] for p in cs)/4, sum(p[1] for p in cs)/4)
            shrunk = []
            for p in cs:
                d = math.hypot(p[0]-c[0], p[1]-c[1]); k = (d-gap)/d
                shrunk.append(rot((c[0]+(p[0]-c[0])*k, c[1]+(p[1]-c[1])*k)))
            colour = FRAME if mono else (HEADER if j == 0 else (ROW_A if j % 2 else ROW_B))
            out.append((shrunk, colour))
    return out

def bow_points(centre):
    x, y = centre
    a = math.radians(-20)
    def r(p):  # rotate about the bow centre
        dx, dy = p[0]-x, p[1]-y
        return (x + dx*math.cos(a) - dy*math.sin(a), y + dx*math.sin(a) + dy*math.cos(a))
    left = [r((x, y)), r((x-BW, y-BH)), r((x-BW, y+BH))]
    right = [r((x, y)), r((x+BW, y-BH)), r((x+BW, y+BH))]
    return [rot(p) for p in left], [rot(p) for p in right]

def composition_points():
    pts = [rot(p) for p in (T, R, B, L)]
    for c, _ in BOWS:
        l, rr = bow_points(c); pts += l + rr
    return pts

def fmt(ps, s, ox, oy):
    return ' '.join(f'{x*s+ox:.1f},{y*s+oy:.1f}' for x, y in ps)

def body(s, ox, oy, mono=False):
    out = []
    # String
    pts = [rot(p) for p in (S0, S1, S2, S3, S4, S5, S6)]
    q = [(x*s+ox, y*s+oy) for x, y in pts]
    out.append(f'<path d="M{q[0][0]:.1f},{q[0][1]:.1f} C{q[1][0]:.1f},{q[1][1]:.1f} {q[2][0]:.1f},{q[2][1]:.1f} {q[3][0]:.1f},{q[3][1]:.1f} '
               f'C{q[4][0]:.1f},{q[4][1]:.1f} {q[5][0]:.1f},{q[5][1]:.1f} {q[6][0]:.1f},{q[6][1]:.1f}" fill="none" '
               f'stroke="#FFFFFF" stroke-width="{s*0.045:.1f}" stroke-linecap="round"{"" if mono else " opacity=\"0.9\""}/>')
    for c, colour in BOWS:
        col = FRAME if mono else colour
        for tri in bow_points(c):
            out.append(f'<polygon points="{fmt(tri, s, ox, oy)}" fill="{col}" stroke="{col}" '
                       f'stroke-width="{s*0.03:.1f}" stroke-linejoin="round"/>')
    if not mono:
        frame = [rot(p) for p in (T, R, B, L)]
        out.append(f'<polygon points="{fmt(frame, s, ox, oy)}" fill="{FRAME}" stroke="{FRAME}" '
                   f'stroke-width="{s*0.09:.1f}" stroke-linejoin="round"/>')
    for poly, colour in cells(mono):
        out.append(f'<polygon points="{fmt(poly, s, ox, oy)}" fill="{colour}" stroke="{colour}" '
                   f'stroke-width="{s*0.03:.1f}" stroke-linejoin="round"/>')
    return '\n'.join(out)

def fit_box(size):
    """Scale and offset so the kite and bows fill a size x size box centred on the canvas."""
    ps = composition_points()
    x0, x1 = min(p[0] for p in ps), max(p[0] for p in ps)
    y0, y1 = min(p[1] for p in ps), max(p[1] for p in ps)
    s = size / max(x1-x0, y1-y0)
    return s, 512 - (x0+x1)/2*s, 512 - (y0+y1)/2*s

def fit_circle(radius):
    """Scale and offset so the kite and bows sit inside a circle centred on the canvas."""
    ps = composition_points()
    cx = (min(p[0] for p in ps) + max(p[0] for p in ps))/2
    cy = (min(p[1] for p in ps) + max(p[1] for p in ps))/2
    far = max(math.hypot(p[0]-cx, p[1]-cy) for p in ps)
    s = radius / far
    return s, 512 - cx*s, 512 - cy*s

def svg(content, bg=True):
    defs = (f'<defs><linearGradient id="sky" x1="0" y1="0" x2="1" y2="1">'
            f'<stop offset="0" stop-color="{SKY_TOP}"/><stop offset="1" stop-color="{SKY_BOTTOM}"/>'
            f'</linearGradient></defs>')
    back = '<rect width="1024" height="1024" fill="url(#sky)"/>' if bg else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
            f'{defs}{back}\n{content}\n</svg>\n')

full = fit_box(760)
adaptive = fit_circle(318)   # safe zone: 66/108 of the canvas, radius ~338 px
open('icon.svg', 'w').write(svg(body(*full)))
open('icon_foreground.svg', 'w').write(svg(body(*adaptive), bg=False))
open('icon_monochrome.svg', 'w').write(svg(body(*adaptive, mono=True), bg=False))
open('icon_background.svg', 'w').write(svg('', bg=True))

# Desktop (macOS, Windows): the full icon on a rounded tile with a margin.
def desktop():
    inner = svg(body(*full)).split('\n', 1)[1].rsplit('\n</svg>', 1)[0]
    defs = (f'<defs><linearGradient id="sky" x1="0" y1="0" x2="1" y2="1">'
            f'<stop offset="0" stop-color="{SKY_TOP}"/><stop offset="1" stop-color="{SKY_BOTTOM}"/>'
            f'</linearGradient><clipPath id="tile"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath></defs>')
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{defs}'
            f'<g clip-path="url(#tile)"><g transform="translate(100 100) scale({824/1024:.6f})">'
            f'<rect width="1024" height="1024" fill="url(#sky)"/>\n{inner}\n</g></g></svg>\n')

open('icon_desktop.svg', 'w').write(desktop())
