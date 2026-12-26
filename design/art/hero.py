"""docs/assets/hero.svg: the banner of the README. The steps of a test light up while the phone follows them.
Without animation (or with reduced motion) it shows the finished run."""
from type import text, width

INK, PAPER, MUTED, DIM = "#10121B", "#F6F3EC", "#A9AFC2", "#6C7390"
LAMP, PASS, CURTAIN = "#FFD27A", "#5FD6A6", "#E5533D"
W, H, CYCLE = 1280, 560, 11.0
STEPS = [("Given", "the app is launched", 0.6), ("When", 'I enter "${email}" into the "Email" field', 1.7),
         ("And", 'I enter "${password}" into the "Password" field', 3.1), ("And", 'I tap "Log in"', 4.6),
         ("Then", 'I should see "Welcome back"', 5.9)]
END = 10.4
css, body = [], []


def show(name, start, stop=END, fade=0.18):
    """A class that is visible from `start` to `stop` seconds of the loop, and always when nothing moves."""
    p = lambda t: f"{100 * t / CYCLE:.2f}%"
    css.append(f"@keyframes {name}{{0%,{p(start)}{{opacity:0}}{p(start + fade)},{p(stop)}{{opacity:1}}{p(min(stop + .3, CYCLE))},100%{{opacity:0}}}}"
               f".{name}{{animation:{name} {CYCLE}s linear -8s infinite}}")


def grow(name, start, end, w):
    p = lambda t: f"{100 * t / CYCLE:.2f}%"
    css.append(f"@keyframes {name}{{0%,{p(start)}{{width:0}}{p(end)},{p(END)}{{width:{w}px}}{p(END + .3)},100%{{width:0}}}}"
               f".{name}{{animation:{name} {CYCLE}s steps(14) -8s infinite}}")


# ---- the light
body.append(f'''<defs>
<linearGradient id="beam" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{LAMP}" stop-opacity=".42"/><stop offset="1" stop-color="{LAMP}" stop-opacity=".04"/></linearGradient>
<radialGradient id="pool"><stop offset="0" stop-color="{LAMP}" stop-opacity=".5"/><stop offset=".6" stop-color="{LAMP}" stop-opacity=".18"/><stop offset="1" stop-color="{LAMP}" stop-opacity="0"/></radialGradient>
<clipPath id="card"><rect width="{W}" height="{H}" rx="18"/></clipPath>
<clipPath id="glass"><rect x="894" y="84" width="212" height="404" rx="26"/></clipPath>
</defs><g clip-path="url(#card)"><rect width="{W}" height="{H}" fill="{INK}"/>
<filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="16"/></filter>
<path d="M1186 -90L1216 -70L1190 524H784Z" fill="url(#beam)" filter="url(#soft)"/><ellipse cx="984" cy="516" rx="262" ry="34" fill="url(#pool)"/>''')

# ---- words
body.append(f'<g><circle cx="74" cy="66" r="10" fill="{LAMP}"/><path d="M69.6 66.4l3.2 3.2 5.8-6.2" fill="none" stroke="{INK}" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/></g>')
body.append(text("Understudy", 94, 73, 21, PAPER, "bold"))
body.append(text("Your agent changed it.", 62, 158, 72, PAPER, "display", track=-1.2))
body.append(text("Now see it proven.", 62, 234, 72, PAPER, "display", track=-1.2))
body.append(text("Understudy runs your mobile app on a simulator or emulator, step by step,", 64, 284, 18.5, MUTED))
body.append(text("and your coding agent keeps the tests true to the app. Free and open source.", 64, 311, 18.5, MUTED))

y0, gap = 368, 31
for i, (kw, rest, at) in enumerate(STEPS):
    y = y0 + i * gap
    show(f"s{i}", at + 0.35)
    body.append(f'<circle cx="74" cy="{y - 6}" r="8" fill="none" stroke="{DIM}" stroke-width="1.6"/>')
    body.append(f'<g class="s{i}"><circle cx="74" cy="{y - 6}" r="9" fill="{PASS}"/><path d="M70 {y - 5.8}l2.9 2.9 5.2-5.6" fill="none" stroke="{INK}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></g>')
    w = width(kw + " ", "mono", 16.5)
    for cls, a, b in (("", DIM, DIM), (f' class="s{i}"', LAMP, PAPER)):
        body.append(f"<g{cls}>" + text(kw, 96, y, 16.5, a, "mono") + text(rest, 96 + w, y, 16.5, b, "mono") + "</g>")
show("sum", 7.2)
body.append(f'<g class="sum">' + text("Passed from memory. 0 model calls.", 96, y0 + 5 * gap + 6, 16.5, PASS, "bold") + "</g>")

# ---- the phone
cx = 1000
body.append(f'<rect x="884" y="74" width="232" height="424" rx="36" fill="#05060A" stroke="#3A3F55" stroke-width="2"/><g clip-path="url(#glass)">'
            f'<rect x="894" y="84" width="212" height="404" fill="#F7F8FB"/>')
body.append(f'<rect x="966" y="94" width="68" height="17" rx="8.5" fill="#05060A"/>')
body.append(f'<rect x="966" y="250" width="68" height="68" rx="17" fill="#2F55D4"/><path d="M986 285l10 10 19-21" fill="none" stroke="#fff" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>')
show("app", 0.5)
A = '<g class="app"><rect x="894" y="118" width="212" height="370" fill="#F7F8FB"/>'
A += text("Log in", 914, 168, 25, "#171A26", "bold") + text("Email", 914, 201, 11.5, "#6A7084", "bold") + text("Password", 914, 268, 11.5, "#6A7084", "bold")
for y in (210, 277):
    A += f'<rect x="914" y="{y}" width="172" height="36" rx="9" fill="#fff" stroke="#CDD2DF" stroke-width="1.4"/>'
A += f'<rect x="914" y="338" width="172" height="40" rx="11" fill="#2F55D4"/>' + text("Log in", cx, 363, 14.5, "#fff", "bold", "middle")
grow("t0", 1.75, 2.6, 160); grow("t1", 3.15, 4.0, 160)
A += f'<clipPath id="c0"><rect class="t0" x="922" y="212" width="160" height="32"/></clipPath><g clip-path="url(#c0)">' + text("sam@example.com", 925, 233, 13, "#171A26") + "</g>"
A += f'<clipPath id="c1"><rect class="t1" x="922" y="279" width="160" height="32"/></clipPath><g clip-path="url(#c1)">' + "".join(f'<circle cx="{929 + i * 11}" cy="295" r="3.2" fill="#171A26"/>' for i in range(9)) + "</g>"
A += "</g>"
body.append(A)
show("done", 5.55)
body.append(f'<g class="done"><rect x="894" y="84" width="212" height="404" fill="#F7F8FB"/><rect x="966" y="94" width="68" height="17" rx="8.5" fill="#05060A"/>'
            f'<circle cx="{cx}" cy="240" r="34" fill="{PASS}"/><path d="M984 241l11 11 20-22" fill="none" stroke="#0B2A1F" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>'
            + text("Welcome back", cx, 312, 22, "#171A26", "bold", "middle") + text("Sam", cx, 336, 14, "#6A7084", "sans", "middle") + "</g>")
# touches
for i, (x, y, at) in enumerate([(990, 228, 1.45), (990, 295, 2.85), (1040, 358, 4.7)]):
    p = lambda t: f"{100 * t / CYCLE:.2f}%"
    css.append(f"@keyframes h{i}{{0%,{p(at)}{{opacity:0;transform:scale(.3)}}{p(at + .12)}{{opacity:.85;transform:scale(.7)}}{p(at + .55)},100%{{opacity:0;transform:scale(1.5)}}}}"
               f".h{i}{{animation:h{i} {CYCLE}s ease-out -8s infinite;transform-origin:{x}px {y}px}}")
    body.append(f'<circle class="touch h{i}" cx="{x}" cy="{y}" r="20" fill="{LAMP}" fill-opacity=".45" stroke="{CURTAIN}" stroke-width="2.5"/>')
body.append("</g></g>")

css.append(".touch{opacity:0}@media (prefers-reduced-motion:reduce){*{animation:none!important}}")


def hero(animated=True):
    style = "".join(css) if animated else ".touch{opacity:0}"
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" role="img" aria-label="Understudy. Your agent changed it. Now see it proven. '
            f'Understudy runs your mobile app on a simulator or emulator, step by step, and your coding agent keeps the tests true to the app. Free and open source.">'
            f'<style>{style}</style>' + "\n".join(body) + "</svg>\n")
