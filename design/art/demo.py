#!/usr/bin/env python3
"""Records a real run for the README: docs/assets/demo.webp. The text appears when the program printed it, next to the video of the simulator.
Only the start of the app is cut. Needs ffmpeg, img2webp and `pip install pillow uharfbuzz`; run it under scripts/device-lock.sh.
  demo.py <simulator udid> [playbook]"""
import os, pathlib, pty, re, signal, subprocess, sys, tempfile, time
from PIL import Image, ImageDraw, ImageFont
import type as fonts

ROOT = pathlib.Path(__file__).resolve().parents[2]
udid, playbook = sys.argv[1], (sys.argv[2:] or ["playbooks/wdio/login.feature.md"])[0]
command = ["understudy", "run", playbook, "--policy", "offline"]
work = pathlib.Path(tempfile.mkdtemp())

# ---- record
video = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec", "h264", "--force", str(work / "v.mov")], stderr=subprocess.PIPE, text=True)
while "Recording started" not in video.stderr.readline(): pass
t0, lines, pending = time.monotonic(), [], b""
pid, fd = pty.fork()
if pid == 0:
    os.chdir(ROOT); os.execv(ROOT / ".build/release/understudy", command + ["--device", udid])
while True:
    try: chunk = os.read(fd, 4096)
    except OSError: break
    if not chunk: break
    pending += chunk
    *done, pending = pending.split(b"\n")
    lines += [(time.monotonic() - t0, re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", l.decode()).rstrip("\r")) for l in done]
code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
time.sleep(1.2); video.send_signal(signal.SIGINT); video.wait()
if code: sys.exit(f"the run failed: {code}\n" + "\n".join(l for _, l in lines))

# ---- the times: the video from just before the first step, the text at its own pace
FPS, Z = 12, 1.5          # Z: pixels per unit; everything below is drawn on 1200 x 690 units
first = next(t for t, l in lines if re.match(r"[✓✗]", l))
last = next(t for t, l in lines if l.startswith("model calls"))
start, end = first - 0.9, last + 0.4
frames = work / "f"; frames.mkdir()
subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{start:.3f}", "-t", f"{end - start:.3f}", "-i", str(work / "v.mov"), "-vf", f"fps={FPS},scale={round(296 * Z)}:-2:flags=lanczos", str(frames / "%04d.png")], check=True)
pictures = [Image.open(f).convert("RGB") for f in sorted(frames.glob("*.png"))]

# ---- draw
W, H, INK, PANEL = 1200, 690, "#10121B", "#171A25"
file = fonts.FONTS / fonts.FILES["mono"][0].split("/")[1]
fonts._font("mono")
def mono(weight, size=17):
    f = ImageFont.truetype(str(file), size * Z); f.set_variation_by_axes([weight]); return f
REG, BOLD = mono(430), mono(680)
def z(*v): return tuple(round(x * Z) for x in v)
def zz(*v): return tuple(round(x * Z * 2) for x in v)      # the frame is drawn twice as large and scaled down
pw, ph = (n / Z for n in pictures[0].size)
mask = Image.new("L", zz(pw, ph), 0); ImageDraw.Draw(mask).rounded_rectangle((0, 0, mask.width - 1, mask.height - 1), 36 * Z * 2, fill=255)
mask = mask.resize(pictures[0].size, Image.LANCZOS)
px, py = W - pw - 46, (H - ph) / 2
base = Image.new("RGB", zz(W, H), INK); d = ImageDraw.Draw(base)
d.rounded_rectangle(zz(30, 30, px - 40, H - 30), 14 * Z * 2, fill=PANEL)
for i, c in enumerate(("#E5533D", "#FFD27A", "#5FD6A6")): d.ellipse(zz(50 + i * 20, 46, 62 + i * 20, 58), fill=c)
d.rounded_rectangle(zz(px - 9, py - 9, px + pw + 9, py + ph + 9), 45 * Z * 2, fill="#05060A", outline="#3A3F55", width=round(3 * Z))
base = base.resize(z(W, H), Image.LANCZOS)
x0, y0, row = 52, 92, 33
columns = int((px - 40 - x0 - 24) * Z // REG.getlength("M"))
shown = [(t, l) for t, l in lines if l.strip() and (re.match(r"[✓✗]", l) or l.startswith(("Scenario", "PASSED", "model calls")))]


def draw(t, picture, typed):
    im = base.copy(); d = ImageDraw.Draw(im)
    def put(x, y, text, font, fill, **more): d.text(z(x, y), text, font=font, fill=fill, **more)
    put(x0, y0, "$ ", BOLD, "#FFD27A"); put(x0 + 21, y0, " ".join(command)[:typed], REG, "#F6F3EC")
    y = y0 + 48
    for at, l in shown:
        if at > t: break
        m = re.match(r"([✓✗]) (\d+) (\S+)\s+(\w+) (.*?)\s\s+([\d,.]+ m?s)$", l)
        if m:
            mark, _, lane, kw, rest, ms = m.groups()
            cx, cy = x0 + 8, y + 12
            d.line([z(cx - 6, cy), z(cx - 1, cy + 5), z(cx + 7, cy - 6)], fill="#5FD6A6", width=round(3 * Z), joint="curve")
            put(x0 + 30, y, kw, BOLD, "#FFD27A")
            room = columns - 3 - len(kw) - 9
            put(x0 + 30 + BOLD.getlength(kw + " ") / Z, y, rest if len(rest) <= room else rest[:room - 1] + "…", REG, "#F6F3EC")
            put(px - 62, y, ms, REG, "#6C7390", anchor="ra")
        else:
            l = re.sub(r"\s+", " ", l)
            if l.startswith(("PASSED", "Scenario")) and l != shown[0][1]: y += 14
            put(x0, y, l, BOLD if l.startswith("PASSED") else REG, "#5FD6A6" if l.startswith(("PASSED", "model")) else "#A9AFC2")
        y += row
    im.paste(picture, z(px, py), mask)
    return im


full = len(" ".join(command))
out, holds = [], []
def add(im, ms):
    if out and im.tobytes() == out[-1].tobytes(): holds[-1] += ms
    else: out.append(im); holds.append(ms)
for n in range(0, full + 1, 3): add(draw(-1, pictures[0], n), 60)
for i, p in enumerate(pictures): add(draw(start + i / FPS, p, full), 1000 // FPS)
add(draw(1e9, pictures[-1], full), 3500)
args = ["img2webp", "-loop", "0", "-lossy", "-q", "72", "-m", "4"]
for i, (im, ms) in enumerate(zip(out, holds)):
    f = work / f"o{i:04d}.png"; im.save(f); args += ["-d", str(ms), str(f)]
target = ROOT / "docs/assets/demo.webp"
subprocess.run(args + ["-o", str(target)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
out[-1].save(work / "still.png")
print(f"{target.relative_to(ROOT)}: {target.stat().st_size // 1024} KB, {len(out)} pictures, {sum(holds) / 1000:.1f} s; {work}")
