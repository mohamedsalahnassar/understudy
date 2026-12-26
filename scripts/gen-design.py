#!/usr/bin/env python3
"""design/tokens.json (+ design/components.css) -> generated design files.

Outputs:
  Sources/DesignSystem/Tokens.generated.swift     lane and status names, and the CSS embedded as strings
  docs/development/design-system.md               the token table between the tokens:start/end markers

Usage: scripts/gen-design.py [--check]
  --check  write nothing; exit 1 if any output is stale.
Exits 2 (in both modes) if a text/background pair misses its WCAG contrast minimum or
components.css contains a literal colour. Python standard library only.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOKENS = os.path.join(ROOT, "design", "tokens.json")
COMPONENTS = os.path.join(ROOT, "design", "components.css")
OUT_SWIFT = os.path.join(ROOT, "Sources", "DesignSystem", "Tokens.generated.swift")
OUT_DOC = os.path.join(ROOT, "docs", "development", "design-system.md")

WEIGHTS = {"regular": 400, "medium": 500, "semibold": 600, "bold": 700}
THEMES = ("light", "dark")


def load():
    with open(TOKENS, encoding="utf-8") as f:
        t = json.load(f)
    with open(COMPONENTS, encoding="utf-8") as f:
        components = f.read()
    return t, components


def kebab(name):
    return re.sub(r"(?<=[a-z0-9])([A-Z])", lambda m: "-" + m.group(1), name).lower()


def rgb(hex_colour):
    h = hex_colour.lstrip("#")
    if not re.fullmatch(r"[0-9A-Fa-f]{6}", h):
        sys.exit(f"tokens.json: bad colour {hex_colour!r} (need #RRGGBB)")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def to_hex(c):
    return "#%02X%02X%02X" % tuple(c)


def mix(fg, bg, alpha):
    return tuple(round(f * alpha + b * (1 - alpha)) for f, b in zip(fg, bg))


def luminance(c):
    def lin(v):
        v /= 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(v) for v in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def ratio(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def all_colours(t):
    return {**t["color"], **t["lane"]}


def resolve(t, name, theme):
    colours = all_colours(t)
    if name.startswith("tint:"):
        base = rgb(colours[name[5:]][theme])
        return mix(base, rgb(t["color"]["surface"][theme]), t["tint"][theme])
    return rgb(colours[name][theme])


def contrast_report(t):
    rows = []
    for fg, bg, minimum in t["contrast"]["pairs"]:
        for theme in THEMES:
            r = ratio(resolve(t, fg, theme), resolve(t, bg, theme))
            rows.append((theme, fg, bg, minimum, r))
    return rows


def validate(t, components):
    errors = [f"contrast {theme}: {fg} on {bg} is {r:.2f}:1, needs {m}:1"
              for theme, fg, bg, m, r in contrast_report(t) if r < m]
    stripped = re.sub(r"/\*.*?\*/", "", components, flags=re.S)
    for m in re.finditer(r"#[0-9a-fA-F]{3,8}\b(?![^{]*\{)|\b(?:rgba?|hsla?|oklch)\(", stripped):
        errors.append(f"components.css: literal colour {m.group(0)!r}; use a token variable")
    known = set(re.findall(r"(--[\w-]+):", css_tokens(t)))
    for var in sorted(set(re.findall(r"var\((--[\w-]+)", stripped))):
        if var not in known:
            errors.append(f"components.css: {var} is not defined by tokens.json")
    return errors


# ---------- CSS ----------

def theme_vars(t, theme):
    lines = []
    for name, c in t["color"].items():
        lines.append(f"--color-{kebab(name)}: {c[theme]};")
    surface = rgb(t["color"]["surface"][theme])
    for status in t["status"].values():
        n = status["color"]
        lines.append(f"--color-{kebab(n)}-tint: {to_hex(mix(rgb(t['color'][n][theme]), surface, t['tint'][theme]))};")
    for name, c in t["lane"].items():
        lines.append(f"--lane-{name}: {c[theme]};")
        lines.append(f"--lane-{name}-tint: {to_hex(mix(rgb(c[theme]), surface, t['tint'][theme]))};")
    for name, e in t["elevation"].items():
        lines.append(f"--elevation-{name}: 0 {e['y']}px {e['blur']}px rgb(0 0 0 / {e['opacity'][theme]:.2f});")
    return lines


def css_tokens(t):
    static = [f"--font-{n}: {f['web']};" for n, f in t["type"]["font"].items()]
    for name, s in t["type"]["scale"].items():
        k = kebab(name)
        static += [f"--text-{k}-size: {s['size'] / 16:g}rem;", f"--text-{k}-line: {s['line'] / 16:g}rem;",
                   f"--text-{k}-weight: {WEIGHTS[s['weight']]};"]
    static += [f"--space-{n}: {v}px;" for n, v in t["space"].items()]
    static += [f"--radius-{n}: {v}px;" for n, v in t["radius"].items()]
    static += [f"--motion-{n}: {v}ms;" for n, v in t["motion"]["duration"].items()]
    static += [f"--ease-{n}: cubic-bezier({', '.join(f'{x:g}' for x in v)});" for n, v in t["motion"]["easing"].items()]

    def block(selector, lines, indent=""):
        body = "".join(f"{indent}  {line}\n" for line in lines)
        return f"{indent}{selector} {{\n{body}{indent}}}\n"

    light, dark = theme_vars(t, "light"), theme_vars(t, "dark")
    return (
        "/* GENERATED from design/tokens.json by scripts/gen-design.py. Do not edit. */\n"
        + block(":root", static)
        + block(':root, [data-theme="light"]', light)
        + "@media (prefers-color-scheme: dark) {\n"
        + block(':root:not([data-theme="light"])', dark, "  ")
        + "}\n"
        + block('[data-theme="dark"]', dark)
    )


# ---------- Swift ----------

def swift_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def raw_string(s):
    delim = "#"
    while f'"""{delim}' in s:
        delim += "#"
    return f'{delim}"""\n{s.rstrip()}\n"""{delim}'


def swift(t, components):
    out = ["// GENERATED from design/tokens.json and design/components.css by scripts/gen-design.py. Do not edit.",
           ""]
    lanes = list(t["lane"])
    cases = ", ".join(f'{n.lower()} = "{n}"' for n in lanes)
    out.append("/// Which part of the engine resolved a step. Raw values match `Lane` in the core contract.")
    out.append("public enum DSLane: String, CaseIterable, Sendable {")
    out.append(f"  case {cases}")
    for prop, getter in (("title", lambda n: swift_str(t["lane"][n]["title"])),
                         ("detail", lambda n: swift_str(t["lane"][n]["description"]))):
        out.append(f"  public var {prop}: String {{")
        out.append("    switch self {")
        out += [f"    case .{n.lower()}: return {getter(n)}" for n in lanes]
        out.append("    }\n  }")
    out.append("}\n")

    statuses = list(t["status"])
    out.append("/// Run / step status. Always shown as shape + word + colour.")
    out.append("public enum DSStatus: String, CaseIterable, Sendable {")
    out.append(f"  case {', '.join(statuses)}")
    for prop, key, note in (("label", "label", ""), ("svgPath", "path", "/// 16x16 path, fill-rule evenodd, for HTML.")):
        if note:
            out.append(f"  {note}")
        out.append(f"  public var {prop}: String {{")
        out.append("    switch self {")
        out += [f"    case .{n}: return {swift_str(t['status'][n][key])}" for n in statuses]
        out.append("    }\n  }")
    out.append("}\n")

    out.append("/// CSS for HTML output, compiled in so it is available without locating a resource bundle.")
    out.append("public enum DSCSS {")
    out.append(f"  public static let tokens = {raw_string(css_tokens(t))}")
    out.append(f"  public static let components = {raw_string(components)}")
    out.append("}")
    return "\n".join(out) + "\n"


def token_table(t):
    rows = ["| Colour | Light | Dark | Used for |", "|---|---|---|---|"]
    for name, c in t["color"].items():
        rows.append(f"| `{name}` | `{c['light']}` | `{c['dark']}` | {c['use']} |")
    rows += ["", "| Lane | Name | Light | Dark | Meaning |", "|---|---|---|---|---|"]
    for name, c in t["lane"].items():
        rows.append(f"| `{name}` | {c['title']} | `{c['light']}` | `{c['dark']}` | {c['description']} |")
    rows += ["", "| Type | Size / line (pt) | Weight | Family |", "|---|---|---|---|"]
    for name, s in t["type"]["scale"].items():
        rows.append(f"| `{name}` | {s['size']} / {s['line']} | {s['weight']} | {'SF Mono' if s['design'] == 'mono' else 'SF Pro'} |")
    spacing = ", ".join(str(v) for v in t["space"].values())
    radius = ", ".join(f"{n} {v}" for n, v in t["radius"].items())
    motion = ", ".join(f"{n} {v} ms" for n, v in t["motion"]["duration"].items())
    elevation = ", ".join(f"{n} (y {e['y']}, blur {e['blur']})" for n, e in t["elevation"].items())
    rows += ["", f"- Spacing (4-pt grid): {spacing}", f"- Radius: {radius}", f"- Elevation: {elevation}",
             f"- Motion: {motion}; reduced motion turns it off"]
    return "\n".join(rows)


def design_doc(t):
    with open(OUT_DOC, encoding="utf-8") as f:
        doc = f.read()
    start, end = "<!-- tokens:start -->", "<!-- tokens:end -->"
    if start not in doc or end not in doc:
        sys.exit(f"gen-design: {OUT_DOC} lost its {start} / {end} markers")
    head, rest = doc.split(start, 1)
    return head + start + "\n" + token_table(t) + "\n" + end + rest.split(end, 1)[1]


def main(argv):
    check = "--check" in argv
    t, components = load()
    errors = validate(t, components)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 2
    outputs = {OUT_SWIFT: swift(t, components), OUT_DOC: design_doc(t)}
    stale = []
    for path, content in outputs.items():
        try:
            with open(path, encoding="utf-8") as f:
                current = f.read()
        except FileNotFoundError:
            current = None
        if current == content:
            continue
        stale.append(os.path.relpath(path, ROOT))
        if not check:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as f:
                f.write(content)
    if check and stale:
        print("stale: " + ", ".join(stale), file=sys.stderr)
        return 1
    low = min(r for *_, r in contrast_report(t))
    print(f"gen-design: {len(contrast_report(t))} contrast checks passed (lowest {low:.2f}:1); "
          + (f"wrote {', '.join(stale)}" if stale else "everything up to date"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
