"""How it works inside, as pictures: the loop around a change, one step on its way, and the parts of the program."""
from figures import THEMES, svg
from type import text, width


class Sheet:
    def __init__(self, theme, w, h):
        self.c, self.w, self.h, self.out = THEMES[theme], w, h, []

    def box(self, x, y, w, h, fill="card", stroke="line", r=12, dash=False, sw=1.5):
        d = ' stroke-dasharray="6 5"' if dash else ""
        f = "none" if fill is None else self.c[fill]
        self.out.append(f'<rect x="{x + 1}" y="{y + 1}" width="{w - 2}" height="{h - 2}" rx="{r}" fill="{f}" stroke="{self.c[stroke]}" stroke-width="{sw}"{d}/>')

    def say(self, s, x, y, size=16, color="ink", font="sans", anchor="start"):
        self.out.append(text(s, x, y, size, self.c[color], font, anchor))

    def lines(self, rows, x, y, size=15, gap=21, color="muted"):
        for i, r in enumerate(rows): self.say(r, x, y + i * gap, size, color)

    def arrow(self, points, color="muted", dash=False, sw=2):
        d = ' stroke-dasharray="6 5"' if dash else ""
        (x0, y0), (x1, y1) = points[-2:]
        if x1 != x0: s = 1 if x1 > x0 else -1; head = f"M{x1 - 7 * s} {y1 - 6}L{x1} {y1}L{x1 - 7 * s} {y1 + 6}"
        else: s = 1 if y1 > y0 else -1; head = f"M{x1 - 6} {y1 - 7 * s}L{x1} {y1}L{x1 + 6} {y1 - 7 * s}"
        path = "M" + "L".join(f"{x} {y}" for x, y in points)
        self.out.append(f'<g fill="none" stroke="{self.c[color]}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"><path d="{path}"{d}/><path d="{head}"/></g>')

    def done(self, label): return svg(self.w, self.h, label, self.out)


def loop(theme):
    s = Sheet(theme, 1200, 288)
    cards = [("Change", "Your coding agent", ["changes the app, as you", "asked"]), ("Look up", "affected", ["finds the tests it touches,", "and what has none"]),
             ("Run", "run", ["does each step on a real", "simulator or emulator"]), ("Keep true", "Your coding agent", ["amends, adds or deletes", "tests to match the app"]),
             ("Prove", "prove", ["passes twice, and fails", "without its last action"])]
    cw, gap, h = 212, 35, 178
    for i, (title, who, lines) in enumerate(cards):
        x, mark = i * (cw + gap), i in (1, 2, 4)
        s.box(x, 0, cw, h, stroke="mark" if mark else "line")
        s.say(title, x + 18, 46, 27, font="display")
        s.say(("understudy " + who) if mark else who, x + 18, 78, 15 if mark else 16, "mark" if mark else "ink", "mono" if mark else "bold")
        s.lines(lines, x + 18, 114, 16, 23)
        if i < 4: s.arrow([(x + cw + 6, h / 2), (x + cw + gap - 6, h / 2)])
    mid = lambda i: i * (cw + gap) + cw / 2
    s.arrow([(mid(2), h + 4), (mid(2), 236), (mid(0), 236), (mid(0), h + 6)], "you")
    s.say("A test fails and nobody asked for that: fix the app, never the test", mid(1), 264, 16.5, "you", "bold", "middle")
    s.arrow([(mid(4), h + 4), (mid(4), 236), (mid(3) + 60, 236)])
    s.say("You get a report with every", mid(3) + 48, 232, 16, "ink", "bold", "end")
    s.say("check that was changed", mid(3) + 48, 254, 16, "ink", "bold", "end")
    return s.done("The loop around a change. Your coding agent changes the app. understudy affected finds the tests the change touches and what has none. understudy run does each step on a "
                  "real simulator or emulator. Your agent amends, adds or deletes tests to match the app. understudy prove passes each new test twice and makes sure it fails without its last action. "
                  "When a test fails and nobody asked for that, the app is fixed, never the test. You get a report with every check that was changed.")


def step(theme):
    s = Sheet(theme, 1200, 560)
    # the file
    s.say("1  Read the file", 0, 22, 19, font="bold")
    s.box(0, 40, 330, 254, "soft")
    code = [("id: login", "muted"), ("app: { ios: com.example.app }", "muted"), ("data: { email: sam@… }", "muted"), ("", "muted"), ("## Scenario: Log in", "ink"),
            ("* When I enter \"${email}\" …", "ink"), ("* And I tap \"Log in\"", "mark"), ("* Then I should see", "good"), ("  \"Welcome back\"", "good")]
    for i, (l, c) in enumerate(code):
        if l: s.say(l, 18, 68 + i * 25, 15, c, "mono")
    s.lines(["Header: which app, what data, what", "must be true before. A file with a mistake", "stops here, with its line number."], 0, 322, 15.5, 22)
    # the lanes
    x = 392
    s.say("2  Find what the step means, on the live screen", x, 22, 19, font="bold")
    rows = [("Memory", "what worked for this step before"), ("Wording", "\"tap\" + \"Log in\" matches one element"),
            ("Small model, list", "picks from the screen's elements"), ("Small model, picture", "points at the screenshot"),
            ("Cloud model", "off, unless you allow it")]
    for i, (a, b) in enumerate(rows):
        y = 40 + i * 51
        s.box(x, y, 470, 44, stroke="mark" if i < 2 else "line", dash=i == 4, r=9)
        s.say(a, x + 16, y + 28, 16, "ink", "bold")
        s.say(b, x + 190, y + 27, 14, "muted")
    s.lines(["From top to bottom; the first that finds exactly one target wins.", "The first two need no AI model, and are usually all a repeated run uses."], x, 322, 15.5, 22)
    s.arrow([(338, 168), (384, 168)])
    # the act
    x2 = 924
    s.say("3  Do it, and remember", x2, 22, 19, font="bold")
    for i, (a, b) in enumerate([("Guard", "\"Delete account\"? Refused."), ("Tap, type, swipe", "by the test helper"), ("Wait", "until the screen is still"), ("Keep", "picture and elements"), ("Remember", "the way, for next time")]):
        y = 40 + i * 51
        s.box(x2, y, 276, 44, r=9)
        s.say(a, x2 + 14, y + 28, 15.5, font="bold")
        s.say(b, x2 + 262, y + 27, 13.5, "muted", anchor="end")
    s.arrow([(870, 168), (916, 168)])
    # the check
    s.box(0, 392, 1200, 168, "soft", "good")
    s.say("4  Check", 24, 428, 19, font="bold")
    s.say("Then I should see \"Welcome back\"", 24, 462, 16, "good", "mono")
    s.lines(["A check with the text in quotes needs no model.", "There is no second-best match for it."], 24, 498, 15.5, 23)
    for i, (a, l) in enumerate([("Look", ["at the live screen,", "for up to 3 seconds"]), ("Or look inside", ["database, file, setting,", "server calls, your API"]), ("Passed or failed", ["never bent, never healed,", "never taught to pass"])]):
        bx = 472 + i * 240
        s.box(bx, 416, 222, 120, r=9, stroke="good" if i == 2 else "line")
        s.say(a, bx + 16, 448, 17, font="bold")
        s.lines(l, bx + 16, 480, 15, 22)
    return s.done("How a playbook is carried out. One: the file is read; a mistake stops it with its line number. Two: for each step the program looks at the live screen and finds the target, by memory of "
                  "what worked before, by matching the wording, by a small model on the list of elements, by a small model on the picture, or, only if you allow it, by a cloud model. The first that finds "
                  "exactly one target wins, and the first two need no model. Three: the guard refuses what is forbidden, the step is done, the screen settles, a picture is kept, the way is remembered. "
                  "Four: a check looks at the live screen for up to three seconds, or inside the app, and passes or fails. It is never bent.")


def inside(theme):
    s = Sheet(theme, 1200, 590)
    s.box(214, 0, 986, 590, "soft", r=16)
    s.say("Your Mac", 236, 32, 18, "muted", "bold")
    # who
    for y, a, l in [(64, "Coding agent", ["with the skills:", "verify, explore,", "import, run"]), (226, "You, or CI", ["on the command", "line"])]:
        s.box(0, y, 160, 128 if y < 100 else 104)
        s.say(a, 16, y + 32, 17, font="bold")
        s.lines(l, 16, y + 60, 15, 21)
    s.arrow([(166, 128), (252, 128)]); s.say("MCP", 184, 118, 14, "muted", "mono")
    s.arrow([(166, 278), (252, 278)]); s.say("CLI", 184, 268, 14, "muted", "mono")
    # the program
    s.box(260, 52, 560, 410, stroke="mark", sw=2)
    s.say("understudy", 282, 86, 19, "mark", "mono")
    s.say("one Swift program, no daemon", 418, 85, 14.5, "muted")
    parts = [("Playbook reader", ["parses and validates", "the Markdown"]), ("Planner", ["brings the app into the", "state a test needs"]), ("Stub server", ["plays your server, if a", "test asks for it"]),
             ("Engine", ["finds, guards and does", "each step; checks"]), ("Memory, App Map", ["what worked, what", "screens there are"]), ("Prover, impact", ["tests the tests; what a", "change touches"])]
    for i, (a, l) in enumerate(parts):
        x, y = 280 + (i % 3) * 177, 106 + (i // 3) * 118
        s.box(x, y, 166, 106, r=9, stroke="mark" if a == "Engine" else "line")
        s.say(a, x + 13, y + 30, 16, font="bold")
        s.lines(l, x + 13, y + 58, 13.5, 20)
    s.box(280, 344, 520, 100, r=9)
    s.say("Results", 294, 374, 16, font="bold")
    s.lines(["report with pictures, JSON, JUnit, CTRF, Markdown, Allure, PDF;", "exit code that tells \"the app failed\" from \"nobody could judge\""], 294, 402, 14.5, 22)
    # devices
    for y, a, how, l in [(52, "iOS simulator", "simctl", ["XCTest helper reads", "the screen and taps"]), (262, "Android emulator", "adb", ["companion app reads", "the screen and taps"])]:
        s.box(934, y, 244, 176)
        s.say(a, 952, y + 32, 17, font="bold")
        s.lines(l, 952, y + 58, 14.5, 20)
        s.box(952, y + 96, 208, 62, "soft", "good", r=9)
        s.say("Your app", 1056, y + 133, 16, "good", "bold", "middle")
        s.arrow([(828, y + 88), (926, y + 88)]); s.say(how, 877, y + 78, 14, "muted", "mono", "middle")
    # models
    s.box(260, 502, 560, 68, dash=True)
    s.say("Two small models", 282, 532, 16, font="bold"); s.say("only for steps and checks in free wording", 282, 555, 14.5, "muted")
    s.arrow([(540, 466), (540, 498)], dash=True)
    s.box(0, 372, 160, 104, stroke="you", dash=True)
    s.say("Cloud models", 16, 404, 17, "you", "bold"); s.lines(["off, unless you", "ask for them"], 16, 432, 15, 21)
    s.arrow([(254, 424), (168, 424)], "you", dash=True)
    return s.done("The parts of Understudy. A coding agent with the skills talks to it over MCP, you or CI over the command line. The program holds a playbook reader, a planner, a stub server, the engine, "
                  "memory and App Map, prover and impact, and writes results. It drives your app on an iOS simulator through simctl and an XCTest helper, and on an Android emulator through adb and a companion "
                  "app. Two small models on your Mac are used only for steps in free wording. Cloud models are off unless you ask for them.")


def files():
    return {f"{n}-{t}.svg": f(t) for t in THEMES for n, f in (("loop", loop), ("step", step), ("inside", inside))}
