"""Text as SVG paths, so that the pictures of the README look the same on every machine.
Fonts (SIL Open Font License) are downloaded into build/fonts on first use: Fraunces, Instrument Sans, JetBrains Mono."""
import pathlib, urllib.request
import uharfbuzz as hb

ROOT = pathlib.Path(__file__).resolve().parents[2]
FONTS = ROOT / "build/fonts"
SOURCE = "https://github.com/google/fonts/raw/main/ofl/"
FILES = {
    "display": ("fraunces/Fraunces%5BSOFT,WONK,opsz,wght%5D.ttf", {"opsz": 144, "wght": 600, "SOFT": 0, "WONK": 0}),
    "sans": ("instrumentsans/InstrumentSans%5Bwdth,wght%5D.ttf", {"wght": 500}),
    "bold": ("instrumentsans/InstrumentSans%5Bwdth,wght%5D.ttf", {"wght": 650}),
    "mono": ("jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf", {"wght": 450}),
}
_cache = {}


def _font(name):
    if name not in _cache:
        path, axes = FILES[name]
        file = FONTS / path.split("/")[1]
        if not file.exists():
            FONTS.mkdir(parents=True, exist_ok=True)
            urllib.request.urlretrieve(SOURCE + path, file)
        font = hb.Font(hb.Face(file.read_bytes()))
        font.set_variations(axes)
        _cache[name] = font
    return _cache[name]


def shape(text, name, size, track=0.0):
    """(path data at the origin, width)"""
    font = _font(name)
    scale = size / font.face.upem
    buf = hb.Buffer(); buf.add_str(text); buf.guess_segment_properties()
    hb.shape(font, buf, {"calt": False, "liga": False})
    out, x = [], 0.0
    f = lambda v: f"{v:.1f}".rstrip("0").rstrip(".")
    for info, pos in zip(buf.glyph_infos, buf.glyph_positions):
        ox, oy = x + pos.x_offset * scale, -pos.y_offset * scale
        px = lambda v: f(ox + v * scale)
        py = lambda v: f(oy - v * scale)
        funcs = hb.DrawFuncs()
        funcs.set_move_to_func(lambda a, b, d: d.append(f"M{px(a)} {py(b)}"))
        funcs.set_line_to_func(lambda a, b, d: d.append(f"L{px(a)} {py(b)}"))
        funcs.set_quadratic_to_func(lambda a, b, c, e, d: d.append(f"Q{px(a)} {py(b)} {px(c)} {py(e)}"))
        funcs.set_cubic_to_func(lambda a, b, c, e, g, h, d: d.append(f"C{px(a)} {py(b)} {px(c)} {py(e)} {px(g)} {py(h)}"))
        funcs.set_close_path_func(lambda d: d.append("Z"))
        font.draw_glyph(info.codepoint, funcs, out)
        x += pos.x_advance * scale + track
    return "".join(out), x - (track if text else 0)


def width(text, name, size, track=0.0):
    return shape(text, name, size, track)[1]


def text(s, x, y, size, fill, name="sans", anchor="start", track=0.0, extra=""):
    d, w = shape(s, name, size, track)
    x -= {"start": 0, "middle": w / 2, "end": w}[anchor]
    return f'<path transform="translate({x:.1f} {y:.1f})" fill="{fill}" d="{d}"{extra}/>'
