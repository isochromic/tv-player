#!/usr/bin/env python3
"""A pretend Xtream Codes server for the Screenshots workflow (never used by the app itself).

Serves made-up live channels, movies and shows with generated poster/backdrop pictures, so the
Movies, Shows and title pages can be photographed without a real provider login.
The emulator reaches it at http://10.0.2.2:PORT (the host machine). Login: demo / demo.

Usage: python3 mock-xtream.py [port]   (needs Pillow)
"""
import colorsys
import hashlib
import io
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from PIL import Image, ImageDraw, ImageFont

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
BASE = f"http://10.0.2.2:{PORT}"
NOW = int(time.time())

FONT_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"


def font(path, size):
    try:
        return ImageFont.truetype(path, size)
    except OSError:
        return ImageFont.load_default()


# ---- Made-up catalog --------------------------------------------------------------------------

MOVIE_CATS = {
    "10": ("EN | Action", ["Iron Harbor", "Last Signal", "Redline Protocol", "The Quiet Vault", "Steel Monsoon",
                           "Night Courier", "Breakpoint City", "Ashfall", "Ghost Runway", "Cold Circuit"]),
    "11": ("EN | Drama", ["The Paper Orchard", "Small Hours", "A Winter Apart", "Harbor Lights", "The Long Table",
                          "Salt and Cedar", "Undertow", "The Glass House", "Kindred", "Northbound"]),
    "12": ("EN | Comedy", ["Wedding Weekend", "Totally Fine", "The Wrong Cousin", "Bad Timing",
                           "Office Hours", "Road Trip to Nowhere", "Plus One", "Unpacked", "Dog Days", "Family Night"]),
    "13": ("EN | Sci-Fi", ["Orbital", "The Last Colony", "Signal Drift", "Halcyon", "Blue Meridian",
                           "Parallax", "Starfall", "The Ninth Moon", "Echo Array", "Terminus"]),
    "14": ("EN | Kids & Family", ["Pip and the Lantern", "Moonbeam Pirates", "The Paper Dragon", "Snowpaws",
                                  "Tiny Giants", "Robo Pals", "The Cloud Keeper", "Sunny Side Farm", "Ollie Otter",
                                  "Up the Beanstalk"]),
    "15": ("FR | Films", ["Le Dernier Train", "Les Lumières", "Rue des Lilas", "La Promesse", "Minuit à Lyon",
                          "La Nuit Claire", "Les Voisins", "Sous la Pluie", "L'Été Perdu", "Paris Sud"]),
}
SERIES_CATS = {
    "20": ("EN | Drama Series", ["The Estate", "Westward", "Blackwater Bay", "The Firm Hand", "Lighthouse Keepers",
                                 "Silver Lake", "The Hollow", "Inheritance"]),
    "21": ("EN | Comedy Series", ["Flatmates", "Open Late", "The Office Plant", "Neighbors Next Door", "Brunch Club",
                                  "Second Shift", "Odd Jobs", "Mixed Doubles"]),
    "22": ("EN | Crime", ["Cold Case Unit", "The Fixer", "Midnight Precinct", "Dockside", "Paper Trail",
                          "The Informant", "Witness", "Vice Row"]),
    "23": ("EN | Documentary", ["Planet Deep", "Wild Coasts", "Engineering Giants", "Food Roads", "Mountain Life",
                                "Ocean Frontiers", "City at Night", "The Big Migration"]),
}
LIVE_CATS = {"1": "US | News", "2": "US | Sports", "3": "US | Entertainment"}
LIVE = [
    ("1", "US: News 24"), ("1", "US: World Report"), ("1", "US: Metro News"),
    ("2", "US: Sports One"), ("2", "US: Sports Two"), ("2", "US: Golf Live"),
    ("3", "US: Comedy Plus"), ("3", "US: Movies Max"), ("3", "US: Kids Zone"),
]
PLOT = ("A made-up title for app screenshots. Two strangers cross paths on a rainy night and find that "
        "the choices they made years ago have been leading them to this moment all along.")


def seed(text):
    return int(hashlib.sha1(text.encode()).hexdigest()[:8], 16)


def movies():
    out, n = [], 0
    for cid, (_, titles) in MOVIE_CATS.items():
        for t in titles:
            n += 1
            s = seed(t)
            out.append({
                "num": n, "name": t, "stream_type": "movie", "stream_id": 1000 + n,
                "stream_icon": f"{BASE}/img/poster/m{1000 + n}.png",
                "rating": f"{5.5 + (s % 40) / 10:.1f}", "rating_5based": 0,
                "added": str(NOW - n * 86400 // 3), "category_id": cid,
                "container_extension": "mp4", "year": str(2016 + s % 9),
            })
    return out


def series():
    out, n = [], 0
    for cid, (_, titles) in SERIES_CATS.items():
        for t in titles:
            n += 1
            s = seed(t)
            out.append({
                "num": n, "name": t, "series_id": 2000 + n,
                "cover": f"{BASE}/img/poster/s{2000 + n}.png",
                "plot": PLOT, "genre": SERIES_CATS[cid][0].split("| ")[1],
                "rating": f"{6.0 + (s % 35) / 10:.1f}", "last_modified": str(NOW - n * 86400 // 2),
                "category_id": cid, "year": str(2015 + s % 10),
                "backdrop_path": [f"{BASE}/img/backdrop/s{2000 + n}.png"],
            })
    return out


MOVIES = movies()
SERIES = series()
TITLES = {f"m{m['stream_id']}": m["name"] for m in MOVIES} | {f"s{s['series_id']}": s["name"] for s in SERIES}


def movie_info(vid):
    m = next((x for x in MOVIES if str(x["stream_id"]) == vid), MOVIES[0])
    genre = MOVIE_CATS[m["category_id"]][0].split("| ")[1]
    return {
        "info": {
            "name": m["name"], "plot": PLOT, "cast": "Alex Morgan, Sam Rivera, Jordan Lee, Casey Brooks",
            "director": "Taylor Quinn", "genre": genre, "duration_secs": 6300 + seed(m["name"]) % 2400,
            "rating": m["rating"], "releasedate": f"{m['year']}-05-12",
            "backdrop_path": [f"{BASE}/img/backdrop/m{m['stream_id']}.png"],
            "movie_image": m["stream_icon"],
        },
        "movie_data": {"stream_id": m["stream_id"], "name": m["name"], "container_extension": "mp4",
                       "category_id": m["category_id"]},
    }


def series_info(sid):
    s = next((x for x in SERIES if str(x["series_id"]) == sid), SERIES[0])
    episodes = {}
    for season in (1, 2):
        episodes[str(season)] = [{
            "id": str(int(sid) * 100 + season * 10 + e), "episode_num": e, "season": season,
            "title": f"{s['name']} - S{season:02d}E{e:02d} - Chapter {e}", "container_extension": "mp4",
            "info": {"plot": "The team follows a new lead while an old secret comes back.",
                     "duration_secs": 2700, "movie_image": f"{BASE}/img/backdrop/e{sid}_{season}_{e}.png"},
        } for e in range(1, 9)]
    return {
        "seasons": [{"season_number": 1, "name": "Season 1"}, {"season_number": 2, "name": "Season 2"}],
        "info": {"name": s["name"], "plot": PLOT, "genre": s["genre"], "rating": s["rating"],
                 "cast": "Alex Morgan, Sam Rivera, Jordan Lee", "backdrop_path": s["backdrop_path"]},
        "episodes": episodes,
    }


def live_streams():
    return [{"num": i + 1, "name": name, "stream_type": "live", "stream_id": 100 + i,
             "stream_icon": f"{BASE}/img/logo/{100 + i}.png", "epg_channel_id": "",
             "category_id": cid} for i, (cid, name) in enumerate(LIVE)]


def short_epg(sid):
    import base64
    b = lambda s: base64.b64encode(s.encode()).decode()
    start = NOW - NOW % 1800 - 1800
    shows = ["Morning Edition", "The Daily Brief", "Live at Noon", "Game Day", "Evening Report", "Late Show"]
    out = []
    for k in range(6):
        t0 = start + k * 3600
        out.append({"title": b(shows[(int(sid) + k) % len(shows)]), "description": b("Made-up program for screenshots."),
                    "start_timestamp": str(t0), "stop_timestamp": str(t0 + 3600)})
    return {"epg_listings": out}


# ---- Pictures --------------------------------------------------------------------------------

def palette(key):
    h = (seed(key) % 360) / 360
    a = tuple(int(c * 255) for c in colorsys.hsv_to_rgb(h, 0.65, 0.55))
    b = tuple(int(c * 255) for c in colorsys.hsv_to_rgb((h + 0.12) % 1, 0.75, 0.18))
    return a, b


def gradient(w, h, a, b):
    img = Image.new("RGB", (w, h), b)
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        d.line([(0, y), (w, y)], fill=tuple(int(a[i] * (1 - t) + b[i] * t) for i in range(3)))
    return img


def shapes(img, key):
    d = ImageDraw.Draw(img, "RGBA")
    s = seed(key)
    w, h = img.size
    for k in range(4):
        r = int(min(w, h) * (0.25 + ((s >> (k * 3)) % 7) / 14))
        x = (s >> (k * 5)) % w
        y = (s >> (k * 4 + 2)) % h
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, 18 + k * 6))


def wrap(d, text, f, width):
    lines, line = [], ""
    for word in text.split():
        test = (line + " " + word).strip()
        if d.textlength(test, font=f) <= width or not line:
            line = test
        else:
            lines.append(line)
            line = word
    lines.append(line)
    return lines


def poster(key):
    title = TITLES.get(key, key)
    a, b = palette(key)
    img = gradient(400, 600, a, b)
    shapes(img, key)
    d = ImageDraw.Draw(img)
    f = font(FONT_BOLD, 44)
    lines = wrap(d, title.upper(), f, 340)
    y = 600 - 60 - len(lines) * 52
    for ln in lines:
        d.text((30, y), ln, font=f, fill=(255, 255, 255))
        y += 52
    return img


def backdrop(key):
    a, b = palette(key)
    img = gradient(1280, 720, a, b).transpose(Image.Transpose.ROTATE_180)
    shapes(img, key + "bd")
    return img


def logo(key):
    name = dict((str(100 + i), n) for i, (_, n) in enumerate(LIVE)).get(key, key).replace("US: ", "")
    a, _ = palette(name)
    img = Image.new("RGBA", (300, 300), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([10, 60, 290, 240], radius=36, fill=a + (255,))
    f = font(FONT_BOLD, 44)
    initials = "".join(w[0] for w in name.split())[:3]
    tw = d.textlength(initials, font=f)
    d.text(((300 - tw) / 2, 120), initials, font=f, fill=(255, 255, 255))
    return img


CACHE = {}


def picture(path):
    if path in CACHE:
        return CACHE[path]
    parts = path.strip("/").split("/")  # img/<kind>/<key>.png
    kind, key = parts[1], parts[2].rsplit(".", 1)[0]
    img = {"poster": poster, "backdrop": backdrop, "logo": logo}[kind](key)
    buf = io.BytesIO()
    img.save(buf, "PNG")
    CACHE[path] = buf.getvalue()
    return CACHE[path]


# ---- Server ----------------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    def send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        try:
            if u.path.startswith("/img/"):
                return self.send(200, picture(u.path), "image/png")
            if u.path.endswith("/player_api.php"):
                if q.get("username") != "demo" or q.get("password") != "demo":
                    return self.json({"user_info": {"auth": 0}})
                a = q.get("action")
                if a is None:
                    return self.json({"user_info": {"auth": 1, "status": "Active", "exp_date": str(NOW + 90 * 86400),
                                                    "max_connections": "2", "active_cons": "0", "username": "demo"},
                                      "server_info": {"url": "10.0.2.2", "port": str(PORT)}})
                cats = lambda d: [{"category_id": k, "category_name": v[0] if isinstance(v, tuple) else v,
                                   "parent_id": 0} for k, v in d.items()]
                cid = q.get("category_id")
                pick = lambda items: [i for i in items if cid is None or i["category_id"] == cid]
                table = {
                    "get_live_categories": lambda: cats(LIVE_CATS),
                    "get_live_streams": lambda: pick(live_streams()),
                    "get_vod_categories": lambda: cats(MOVIE_CATS),
                    "get_vod_streams": lambda: pick(MOVIES),
                    "get_series_categories": lambda: cats(SERIES_CATS),
                    "get_series": lambda: pick(SERIES),
                    "get_vod_info": lambda: movie_info(q.get("vod_id", "")),
                    "get_series_info": lambda: series_info(q.get("series_id", "")),
                    "get_short_epg": lambda: short_epg(q.get("stream_id", "0")),
                }
                if a in table:
                    return self.json(table[a]())
                return self.json([])
            self.send(404, b"not found", "text/plain")
        except Exception as e:  # keep serving; the log shows what broke
            print("error", self.path, e, flush=True)
            self.send(500, str(e).encode(), "text/plain")

    def json(self, obj):
        self.send(200, json.dumps(obj).encode(), "application/json")

    def log_message(self, fmt, *args):
        print("mock-xtream:", fmt % args, flush=True)


if __name__ == "__main__":
    print(f"mock Xtream server on port {PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
