"""The diagram and the charts, each in a light and a dark version on a transparent background."""
from type import text, width

THEMES = {
    "light": dict(ink="#1A1D29", muted="#5A6072", line="#C9CEDB", card="#FFFFFF", soft="#F3F4F8", you="#B7791F", you_bg="#FFF4DC", mark="#257de0", empty="#E4E7EF", good="#0B7A52"),
    "dark": dict(ink="#ECEEF5", muted="#A3A9BC", line="#3B4157", card="#171A25", soft="#1E2230", you="#FFD27A", you_bg="#2C2618", mark="#338ced", empty="#2B3042", good="#5FD6A6"),
}


def svg(w, h, label, body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" role="img" aria-label="{label}">' + "\n".join(body) + "</svg>\n"


ICONS = {   # drawn on 40 x 40, stroked
    "explore": '<rect x="10" y="3" width="17" height="33" rx="4"/><circle cx="25" cy="22" r="7.5" fill="{card}"/><path d="M30.5 27.5l6 6"/>',
    "review": '<rect x="4" y="5" width="32" height="29" rx="4"/><path d="M9.5 14.5l2.6 2.6 4.6-5M9.5 25.5l2.6 2.6 4.6-5M22 14.5h9M22 25.5h9"/>',
    "write": '<path d="M9 3h15l8 8v26H9zM24 3v8h8M14 19h12M14 25h12M14 31h7"/>',
    "repeat": '<path d="M33 16A14 14 0 0 0 8 13M7 24a14 14 0 0 0 25 3M8 5v8h8M32 35v-8h-8"/><path d="M15.5 20.3l3.2 3.2 6-6.4"/>',
}


def how(theme):
    c = THEMES[theme]
    steps = [("explore", "Explore", "Your coding agent", ["uses the app on a simulator", "and proposes test cases"], False),
             ("review", "Review", "You", ["approve, change or reject", "them on a page"], True),
             ("write", "Write", "Your coding agent", ["writes the approved ones", "as Markdown you keep in git"], False),
             ("repeat", "Repeat", "Your Mac", ["runs them from memory,", "with no AI model"], False)]
    w, h, cw, gap, out = 1200, 232, 270, 40, []
    for i, (icon, title, who, lines, you) in enumerate(steps):
        x = i * (cw + gap)
        out.append(f'<rect x="{x + 1}" y="1" width="{cw - 2}" height="{h - 2}" rx="14" fill="{c["you_bg"] if you else c["card"]}" stroke="{c["you"] if you else c["line"]}" stroke-width="1.5"/>')
        out.append(f'<g transform="translate({x + 22} 24)" fill="none" stroke="{c["you"] if you else c["ink"]}" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">{ICONS[icon].format(card=c["card"])}</g>')
        out.append(text(title, x + 22, 108, 30, c["ink"], "display", track=-0.3))
        out.append(text(who, x + 22, 142, 17.5, c["you"] if you else c["ink"], "bold"))
        for j, line in enumerate(lines):
            out.append(text(line, x + 22, 168 + j * 24, 17, c["muted"]))
        if i < 3:
            ax = x + cw + 7
            out.append(f'<path d="M{ax} {h / 2}h24M{ax + 16} {h / 2 - 7}l8 7-8 7" fill="none" stroke="{c["muted"]}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>')
    return svg(w, h, "Explore: your coding agent uses the app on a simulator and proposes test cases. Review: you approve, change or reject them on a page. "
               "Write: your coding agent writes the approved ones as Markdown you keep in git. Repeat: your Mac runs them from memory, with no AI model.", out)


def bars(theme, rows, title, label):
    """rows: (name, value in seconds, note)"""
    c = THEMES[theme]
    w, left, top, row = 1000, 268, 62, 54
    h, most = top + row * len(rows) + 6, max(r[1] for r in rows)
    full = w - left - 250
    out = [text(title, 0, 26, 21, c["ink"], "bold")]
    for i, (name, value, note) in enumerate(rows):
        y, bw = top + i * row, full * value / most
        out.append(text(name, left - 18, y + 23, 17, c["ink"], "sans", "end"))
        out.append(f'<path d="M{left} {y + 4}h{bw - 5:.1f}a5 5 0 0 1 5 5v18a5 5 0 0 1-5 5H{left}z" fill="{c["mark"]}"/>')
        s = f"{value:.1f} s"
        out.append(text(s, left + bw + 14, y + 24, 18, c["ink"], "bold"))
        out.append(text(note, left + bw + 26 + width(s, "bold", 18), y + 24, 16, c["muted"]))
    out.append(f'<path d="M{left} {top - 6}V{h - 8}" stroke="{c["line"]}" stroke-width="1.5"/>')
    return svg(w, h, label, out)


def journeys(theme, rows, title, label):
    """rows: (app, platform, passed of six). One square for each journey."""
    c = THEMES[theme]
    w, left, top, row, box, gap = 1000, 238, 62, 42, 26, 8
    h, out = top + row * len(rows) + 6, [text(title, 0, 26, 21, c["ink"], "bold")]
    for i, (name, platform, n) in enumerate(rows):
        y = top + i * row
        pw = width(platform, "sans", 17)
        out.append(text(platform, left - 18, y + 20, 17, c["muted"], "sans", "end"))
        out.append(text(name, left - 30 - pw, y + 20, 17, c["ink"], "sans", "end"))
        for k in range(6):
            x = left + k * (box + gap)
            out.append(f'<rect x="{x}" y="{y}" width="{box}" height="{box}" rx="5" fill="{c["mark"]}"/>' if k < n else
                       f'<rect x="{x + 1}" y="{y + 1}" width="{box - 2}" height="{box - 2}" rx="4.5" fill="none" stroke="{c["line"]}" stroke-width="2"/>')
        out.append(text(f"{n} of 6", left + 6 * (box + gap) + 12, y + 20, 17, c["ink"], "bold"))
        if name.startswith("Food"):
            out.append(text("needs an account, none was given", left + 6 * (box + gap) + 74, y + 20, 16, c["muted"]))
    return svg(w, h, label, out)


LOGIN = [("iOS, free wording, first run", 23.4, "6 model calls"), ("iOS, from memory", 11.4, "0 model calls"), ("Android, from memory", 7.0, "0 model calls")]
APPS = [("Time tracker", "Android", 6), ("Car expenses", "Android", 6), ("Recipes", "Android", 5), ("Recipes", "iOS", 3), ("Countdowns", "iOS", 2), ("Food diary", "iOS", 0)]


def files():
    out = {}
    for t in THEMES:
        out[f"how-{t}.svg"] = how(t)
        out[f"login-{t}.svg"] = bars(t, LOGIN, "One login test, start of the app included", "Bar chart. " + "; ".join(f"{n}: {v} seconds, {m}" for n, v, m in LOGIN))
        out[f"journeys-{t}.svg"] = journeys(t, APPS, "Six journeys asked for in each of six unseen apps: 22 of 36 got a passing test",
                                            "; ".join(f"{n}, {p}: {k} of 6" for n, p, k in APPS))
    return out
