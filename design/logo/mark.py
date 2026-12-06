"""The Kroma mark: a teal bar and a lime triangle with a teal gradient leak (a K that doubles as a previous-track symbol)
on a dark circle with gradient depth. Everything is drawn in a 512x512 box centred on 256,256."""

TEAL_HI, TEAL_LO = "#1FF2D8", "#00A39A"
LIME, LIME_DEEP = "#C9FF3F", "#8FE02B"
EDGE = "#0D0F13"   # colour at the circle's rim; also fills square icon backgrounds

def defs(u):
    return f'''<defs>
<linearGradient id="{u}t" gradientUnits="userSpaceOnUse" x1="150" y1="140" x2="190" y2="380"><stop offset="0" stop-color="{TEAL_HI}"/><stop offset="1" stop-color="{TEAL_LO}"/></linearGradient>
<linearGradient id="{u}l" gradientUnits="userSpaceOnUse" x1="250" y1="380" x2="380" y2="140"><stop offset="0" stop-color="{LIME_DEEP}"/><stop offset="1" stop-color="{LIME}"/></linearGradient>
<radialGradient id="{u}d" gradientUnits="userSpaceOnUse" cx="170" cy="130" r="420"><stop offset="0" stop-color="#2E3A40"/><stop offset="0.45" stop-color="#1A2027"/><stop offset="1" stop-color="{EDGE}"/></radialGradient>
<radialGradient id="{u}a" gradientUnits="userSpaceOnUse" cx="256" cy="256" r="190"><stop offset="0" stop-color="{TEAL_HI}" stop-opacity="0.22"/><stop offset="1" stop-color="{TEAL_HI}" stop-opacity="0"/></radialGradient>
<radialGradient id="{u}k" gradientUnits="userSpaceOnUse" cx="120" cy="430" r="230"><stop offset="0" stop-color="{LIME}" stop-opacity="0.16"/><stop offset="1" stop-color="{LIME}" stop-opacity="0"/></radialGradient>
<linearGradient id="{u}r" gradientUnits="userSpaceOnUse" x1="120" y1="20" x2="390" y2="490"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.38"/><stop offset="0.5" stop-color="#FFFFFF" stop-opacity="0.04"/><stop offset="1" stop-color="{TEAL_HI}" stop-opacity="0.22"/></linearGradient>
<linearGradient id="{u}x" gradientUnits="userSpaceOnUse" x1="250" y1="130" x2="380" y2="382"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.9"/><stop offset="0.4" stop-color="#FFFFFF" stop-opacity="0.45"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
<mask id="{u}xm" maskUnits="userSpaceOnUse" x="0" y="0" width="512" height="512"><rect width="512" height="512" fill="url(#{u}x)"/></mask>
<filter id="{u}s" x="-30%" y="-30%" width="160%" height="160%"><feDropShadow dx="0" dy="10" stdDeviation="12" flood-color="#000" flood-opacity="0.45"/></filter>
</defs>'''

def glyph(u):
    """Bar + triangle, optically centred (the triangle is heavier, so the pair sits a touch left).
    The bar's rounded ends line up with the triangle's top and bottom points (y 130 and 382);
    a teal overlay leaks into the triangle from its top and left point, fading toward the bottom right."""
    return f'''<g filter="url(#{u}s)" transform="translate(-6 0)">
<line x1="164" y1="157" x2="164" y2="355" stroke="url(#{u}t)" stroke-width="54" stroke-linecap="round"/>
<polygon points="248,256 370,150 370,362" fill="url(#{u}l)" stroke="url(#{u}l)" stroke-width="40" stroke-linejoin="round"/>
<polygon points="248,256 370,150 370,362" fill="{TEAL_HI}" stroke="{TEAL_HI}" stroke-width="40" stroke-linejoin="round" mask="url(#{u}xm)"/>
</g>'''

def surface(u, square=False):
    """The dark gradient with depth: lit top-left, darker rim, teal glow behind the glyph, lime warmth low left."""
    shape = '<rect width="512" height="512"' if square else '<circle cx="256" cy="256" r="240"'
    rim = '' if square else f'<circle cx="256" cy="256" r="238.5" fill="none" stroke="url(#{u}r)" stroke-width="3"/>'
    return (f'{shape} fill="url(#{u}d)"/>{shape} fill="url(#{u}a)"/>{shape} fill="url(#{u}k)"/>{rim}')

def mark_svg(u="m"):
    """Full badge: circle + glyph (in-app logo, banner, previews)."""
    return defs(u) + surface(u) + glyph(u)

def glyph_svg(u="g"):
    """Glyph only (adaptive icon foreground)."""
    return defs(u) + glyph(u)

def square_svg(u="q"):
    """Full-bleed square (iOS app icon, adaptive icon background); the platform rounds the corners."""
    return defs(u) + surface(u, square=True) + glyph(u)

if __name__ == "__main__":
    open("mark.svg", "w").write(f'<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 512 512">{mark_svg()}</svg>')
