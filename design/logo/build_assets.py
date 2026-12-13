"""Renders the Kroma logo assets (PNG) from mark.py. Needs python3 + node with playwright.
Run from this folder; files land in ./out, then copy them into the apps (see CLAUDE.md, "Brand")."""
import os, subprocess, mark
HERE = os.path.dirname(os.path.abspath(__file__))
KRONA = os.path.normpath(os.path.join(HERE, "../../app/src/main/res/font/krona_one.ttf"))
OUT = os.path.join(os.getcwd(), "out"); os.makedirs(OUT, exist_ok=True)
BG = "#0B0B0F"

def render(name, inner, w, h, bg="transparent"):
    html = f'''<html><head><style>@font-face{{font-family:Krona;src:url("file://{KRONA}")}}
html,body{{margin:0;background:{bg}}}svg{{display:block}}</style></head><body>{inner}</body></html>'''
    page = os.path.join(OUT, f"{name}.html"); open(page, "w").write(html)
    js = f"""const {{chromium}}=require('playwright');(async()=>{{const b=await chromium.launch();const p=await b.newPage({{viewport:{{width:{w},height:{h}}}}});
await p.goto('file://{page}');await p.evaluate(()=>document.fonts.ready);await p.screenshot({{path:'{OUT}/{name}.png',omitBackground:{str(bg=='transparent').lower()}}});await b.close();}})();"""
    script = os.path.join(OUT, f"r_{name}.js"); open(script, "w").write(js)
    subprocess.run(["node", script], check=True)
    os.remove(page); os.remove(script)

def svg(w, h, body, vb="0 0 512 512"):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{vb}">{body}</svg>'

# 1) In-app logo: the round badge, transparent corners (Android drawable-nodpi + iOS imageset)
render("kroma_mark", svg(256, 256, mark.mark_svg("a")), 256, 256)
# 2) Android adaptive icon, 432x432 layers. Launchers show the middle 288px (a circle on most TVs):
#    the badge is scaled so its circle fills exactly that, and the corners take the rim colour.
fit = 'translate(216 216) scale(0.6) translate(-256 -256)'
render("ic_kroma_background", svg(432, 432, f'<rect width="432" height="432" fill="{mark.EDGE}"/><g transform="{fit}">{mark.defs("b") + mark.surface("b")}</g>', "0 0 432 432"), 432, 432, mark.EDGE)
render("ic_kroma_foreground", svg(432, 432, f'<g transform="{fit}">{mark.glyph_svg("c")}</g>', "0 0 432 432"), 432, 432)
# 3) TV banner 640x360 (xhdpi) and 960x540 (xxhdpi): badge + name in Krona One
def banner(w, h):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 640 360">
<defs><radialGradient id="bg" cx="0.22" cy="0.5" r="0.7"><stop offset="0" stop-color="#0E3B3A"/><stop offset="1" stop-color="{BG}"/></radialGradient></defs>
<rect width="640" height="360" fill="url(#bg)"/>
<g transform="translate(150 180) scale(0.36) translate(-256 -256)">{mark.mark_svg("e")}</g>
<text x="262" y="205" font-family="Krona" font-size="64" fill="#F2F2F5">Kroma</text></svg>'''
render("banner_kroma_xhdpi", banner(640, 360), 640, 360, BG)
render("banner_kroma_xxhdpi", banner(960, 540), 960, 540, BG)
# 4) iOS app icon: 1024x1024, opaque, full bleed (iOS rounds the corners itself)
render("ios_icon", svg(1024, 1024, mark.square_svg("i")), 1024, 1024, BG)
# 4b) Fire TV launcher tile: Fire TV ignores android:banner for sideloaded apps and draws the square
#     app icon in the middle of its tile, so this square icon carries the logo above the name.
render("fire_tile", f'''<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 512 512">
<defs><radialGradient id="firebg" cx="0.5" cy="0.38" r="0.7"><stop offset="0" stop-color="#0E3B3A"/><stop offset="1" stop-color="{BG}"/></radialGradient></defs>
<rect width="512" height="512" fill="url(#firebg)"/>
<g transform="translate(256 205) scale(0.56) translate(-256 -256)">{mark.mark_svg("f")}</g>
<text x="256" y="420" text-anchor="middle" font-family="Krona" font-size="66" fill="#F2F2F5">Kroma</text></svg>''', 512, 512, BG)
# 5) Preview: badge, square tile, round launcher crop, small sizes, lockup
render("preview", f'''<svg xmlns="http://www.w3.org/2000/svg" width="900" height="300" viewBox="0 0 900 300"><rect width="900" height="300" fill="{BG}"/>
<g transform="translate(40 40)">{svg(220, 220, mark.mark_svg("p1"))}</g>
<g transform="translate(290 60)"><clipPath id="sq"><rect width="180" height="180" rx="40"/></clipPath><g clip-path="url(#sq)">{svg(180, 180, mark.square_svg("p2"))}</g></g>
<g transform="translate(500 100)">{svg(100, 100, mark.mark_svg("p3"))}</g>
<g transform="translate(620 130)">{svg(40, 40, mark.mark_svg("p4"))}</g>
<g transform="translate(675 138)">{svg(24, 24, mark.mark_svg("p5"))}</g>
<g transform="translate(720 132)">{svg(36, 36, mark.mark_svg("p6"))}</g>
<text x="762" y="160" font-family="Krona" font-size="24" fill="#F2F2F5">Kroma</text></svg>''', 900, 300, BG)
print("wrote", sorted(os.listdir(OUT)))
