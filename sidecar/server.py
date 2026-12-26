#!/usr/bin/env python3
"""Local model sidecar: HTTP JSON on 127.0.0.1. Keeps the tree and the vision model loaded if the Mac has 16 GB or more.

GET  /health   -> {ok, loaded_model, ...}
POST /tree     {step, tree_text, history?, notes?} -> {action, ref?, text?, assertion?, raw, latency_ms}
POST /ground   {instruction, image_b64, width?, height?} -> {x, y, raw, latency_ms}   (pixels of the sent image)
POST /visible  {step, image_b64} -> {visible, raw, latency_ms}   (is the target of the step on the picture at all?)
POST /judge    {statement, tree_text?, image_b64?} -> {passed, reason, raw, latency_ms}
POST /warm     {} -> {loaded: [names], latency_ms}   (loads and warms up the vision model, and the tree model if both can stay)
POST /shutdown -> {ok}

Run with the venv python that has mlx-vlm 0.8.5 (see docs/development/models.md). Prompts for /tree and /ground are
the ones measured in docs/benchmarks.md.
"""
import argparse
import base64
import binascii
import gc
import io
import hmac
import json
import os
import re
import sys
import threading
import time
import traceback
from concurrent.futures import ThreadPoolExecutor, TimeoutError as WorkerTimeout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import socketserver
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"  # models are installed ahead of time; never fetch at run time
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

TOKEN = os.environ.pop("SIDECAR_TOKEN", "").encode()
SERVICE = "model-sidecar"
# The venv lives at <support dir>/venv, so the support directory is found without hard-coding the product name.
SUPPORT_DIR = Path(os.environ.get("SIDECAR_SUPPORT_DIR") or Path(sys.prefix).parent)
_TREE = SUPPORT_DIR / "models" / "Qwen3-VL-2B-Instruct-4bit"   # else where versions before 0.1.0-beta.2 put it: the Hugging Face cache
TREE_MODEL = os.environ.get("SIDECAR_TREE_MODEL") or (str(_TREE) if _TREE.is_dir() else "mlx-community/Qwen3-VL-2B-Instruct-4bit")
VISION_MODEL = os.environ.get("SIDECAR_VISION_MODEL") or str(SUPPORT_DIR / "models" / "MAI-UI-2B-4bit")
CONSTRAIN = os.environ.get("SIDECAR_CONSTRAIN", "1") != "0"


def models_to_keep():
    """How many models stay loaded. Swapping two models costs seconds each way, right when a step waits for an answer."""
    try:
        return max(1, int(os.environ["SIDECAR_KEEP_MODELS"]))
    except (KeyError, ValueError):
        pass
    try:
        return 2 if os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") >= 15 * 2**30 else 1
    except (ValueError, OSError):
        return 1


KEEP_MODELS = models_to_keep()
VISIBLE_IMAGE_SIDE = 640  # /visible only says yes or no: 1.0 s at 874, 0.6 s at 640, same answers on the abstention set (512 let one more absent target through)
MAX_IMAGE_SIDE = 874  # the size the benchmark used; coordinates are normalised, so downscaling is lossless here
MAX_BODY = 40 * 1024 * 1024

MAI_SYS_TERSE = """You are a GUI grounding agent. Locate the UI element the user describes.
Output ONLY the coordinate, with no reasoning:
<answer>
{"coordinate": [x,y]}
</answer>"""


def short_name(model_id):
    return model_id.rstrip("/").split("/")[-1]


# ---------------------------------------------------------------------------------------------------------------
# Model host. Every MLX call happens on one worker thread (MLX streams are thread-local).

class ModelHost:
    def __init__(self):
        self.executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="mlx")
        self.model_id = None
        self.model = None
        self.processor = None
        self.llg_tokenizer = None
        self.last_load = {}
        self.parked = {}  # loaded but not current: model id -> (model, processor, llg_tokenizer)

    def submit(self, fn, *args, timeout=90):
        job = self.executor.submit(fn, *args)
        try:
            return job.result(timeout=timeout)
        except WorkerTimeout:
            if job.done():
                return job.result()
            if job.cancel():
                raise BadRequest("worker queue deadline exceeded")
            # A hung native call cannot be cancelled or joined. Let the client restart a clean process.
            log("worker deadline exceeded, exiting")
            os._exit(124)

    # -- worker thread only below --------------------------------------------------------------------------------

    def ensure(self, model_id):
        if self.model_id == model_id:
            return
        import mlx.core as mx
        from mlx_vlm import load

        if self.model is not None:
            self.parked[self.model_id] = (self.model, self.processor, self.llg_tokenizer)
            self.model = self.processor = self.model_id = self.llg_tokenizer = None
        if model_id in self.parked:
            self.model, self.processor, self.llg_tokenizer = self.parked.pop(model_id)
            self.model_id = model_id
            return
        while len(self.parked) >= KEEP_MODELS:
            self.parked.pop(next(iter(self.parked)))
        gc.collect()
        mx.clear_cache()
        t0 = time.time()
        self.model, self.processor = load(model_id)
        self.model_id = model_id
        load_s = time.time() - t0
        t1 = time.time()
        try:
            self._warm_up(model_id)
        except Exception:
            traceback.print_exc()
        mx.clear_cache()
        self.last_load = {"model": short_name(model_id), "load_s": round(load_s, 2), "warmup_s": round(time.time() - t1, 2)}
        log(f"loaded {self.last_load}")

    def _warm_up(self, model_id):
        """The first generation after a load pays for graph compilation (~9 s measured); pay it now."""
        from PIL import Image

        blank = Image.new("RGB", (402, MAX_IMAGE_SIDE), (255, 255, 255))
        if model_id == VISION_MODEL:
            self.generate(ground_messages("the OK button"), [blank], 16)
        else:
            self.generate(tree_tap_messages('@e1 button "OK"', "Tap OK"), [], 16, schema=tap_schema(["e1"]))
            self.generate(judge_yesno_messages("A button labelled OK is shown.", "", True), [blank], 16,
                          schema=YESNO_SCHEMA)

    def grammar(self, schema):
        """A logits processor that only lets the model write JSON matching `schema`."""
        import llguidance as llg
        import llguidance.hf
        from mlx_vlm.structured import LLGuidanceLogitsProcessor

        if self.llg_tokenizer is None:  # walks the whole vocabulary, so once per loaded model
            self.llg_tokenizer = llguidance.hf.from_tokenizer(getattr(self.processor, "tokenizer", self.processor))
        # Compact separators: the model writes compact JSON, and forcing spaces changed its choices.
        compiler = llg.JsonCompiler(separators=(",", ":"), whitespace_pattern="")
        return LLGuidanceLogitsProcessor(compiler.compile(json.dumps(schema)), self.llg_tokenizer)

    def generate(self, messages, images, max_tokens, schema=None):
        from mlx_vlm import generate

        prompt = self.processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
        kwargs = {}
        if schema is not None and CONSTRAIN:
            try:
                kwargs["logits_processors"] = [self.grammar(schema)]
            except Exception as e:  # constrained decoding is an optimisation of robustness, never required
                log(f"constrained decoding unavailable: {e}")
        out = generate(self.model, self.processor, prompt, images if images else None,
                       max_tokens=max_tokens, temperature=0.0, verbose=False, **kwargs)
        return out.text if hasattr(out, "text") else str(out)


HOST = ModelHost()


# ---------------------------------------------------------------------------------------------------------------
# Prompts and parsing

def user_text(text, with_image=False):
    content = [{"type": "image"}] if with_image else []
    content.append({"type": "text", "text": text})
    return [{"role": "user", "content": content}]


def tree_tap_messages(tree_text, step):
    return user_text(f'Screen elements:\n{tree_text}\nGoal step: "{step}". '
                     'Which element should be tapped? If the element for this step is not in the list, "r" is "none". '
                     'Reply ONLY JSON {"a":"tap","r":"@eN"}.')


def tree_type_messages(tree_text, step, notes, history, literal):
    context = ""
    if notes:
        context += f"Notes: {notes[:1500]}\n"
    if history:
        context += "Previous steps: " + "; ".join(history[-4:]) + "\n"
    want = '{"a":"type","r":"@eN"}' if literal is not None else '{"a":"type","r":"@eN","t":"text to type"}'
    return user_text(f'Screen elements:\n{tree_text}\n{context}Goal step: "{step}". '
                     'Which input field should receive the text? If that field is not in the list, "r" is "none". '
                     f'Reply ONLY JSON {want}.')


def confirm_messages(tree_text, step, ref):
    """Asked about every pick: this model practically never answers "none" by itself, but it can tell that a pick is wrong."""
    line = next(l for l in tree_text.split("\n") if l.startswith(f"@{ref} "))
    return user_text(f'Does tapping the element [{line.split(" ", 1)[1]}] carry out the step "{step}"? '
                     'Reply ONLY JSON {"answer":"yes" or "no"}.')


def tap_schema(refs):
    return {"type": "object",
            "properties": {"a": {"type": "string", "enum": ["tap"]},
                           "r": {"type": "string", "enum": ["@" + r for r in refs] + ["none"]}},
            "required": ["a", "r"], "additionalProperties": False}


def type_schema(refs, literal):
    props = {"a": {"type": "string", "enum": ["type"]}, "r": {"type": "string", "enum": ["@" + r for r in refs] + ["none"]}}
    if literal is None:
        props["t"] = {"type": "string", "maxLength": 200}
    return {"type": "object", "properties": props, "required": list(props), "additionalProperties": False}


def ground_messages(instruction):
    return [{"role": "system", "content": [{"type": "text", "text": MAI_SYS_TERSE}]},
            {"role": "user", "content": [{"type": "image"}, {"type": "text", "text": instruction}]}]


def visible_messages(step):
    return user_text(f'Does this phone screen show an element to carry out the step "{step}"? Answer "no" if that element is not '
                     'on the screen. Reply ONLY JSON {"answer":"yes" or "no"}.', True)


JUDGE_SCHEMA = {"type": "object",
                "properties": {"reason": {"type": "string", "maxLength": 160}, "passed": {"type": "boolean"}},
                "required": ["reason", "passed"], "additionalProperties": False}


def judge_messages(statement, tree_text, with_image):
    parts = []
    if tree_text:
        parts.append(f"Screen elements:\n{tree_text}")
    parts.append(f'Claim about this phone screen: "{statement}"')
    parts.append("Decide whether the claim is true using only what is on the screen. If the screen does not show "
                 'clear evidence, it is false. Reply ONLY JSON {"reason":"short evidence","passed":true or false}.')
    return user_text("\n".join(parts), with_image)


def judge_yesno_messages(statement, tree_text, with_image):
    context = f"Screen elements:\n{tree_text}\n" if tree_text else ""
    return user_text(f'{context}Is this statement true about the phone screen shown? Statement: "{statement}" '
                     'Answer "yes" only if the screen clearly shows it, otherwise "no". '
                     'Reply ONLY JSON {"answer":"yes" or "no"}.', with_image)


YESNO_SCHEMA = {"type": "object", "properties": {"answer": {"type": "string", "enum": ["no", "yes"]}},
                "required": ["answer"], "additionalProperties": False}


def strip_think(t):
    return re.sub(r"<think>.*?</think>", "", t, flags=re.S).replace("</think>", "").strip()


def first_json_object(text):
    """First parseable JSON object in model output (tolerates code fences and chatter)."""
    t = strip_think(text)
    decoder = json.JSONDecoder()
    for i, ch in enumerate(t):
        if ch != "{":
            continue
        try:
            obj, _ = decoder.raw_decode(t[i:])
        except ValueError:
            continue
        if isinstance(obj, dict):
            return obj
    return None


def parse_xy(text, scale):
    t = strip_think(text)
    m = re.search(r"<answer>(.*?)</answer>", t, re.S)
    body = m.group(1) if m else t
    m = (re.search(r'"coordinate"\s*:\s*\[\s*([\d.]+)\s*,\s*([\d.]+)', body)
         or re.search(r'"x"\s*:\s*([\d.]+)\s*,\s*"y"\s*:\s*([\d.]+)', body)
         or re.search(r'\(?\[?\s*([\d.]+)\s*,\s*([\d.]+)\s*\]?\)?', body))
    if not m:
        return None
    try:
        return float(m.group(1)) / scale, float(m.group(2)) / scale
    except ValueError:
        return None


def tree_refs(tree_text):
    return re.findall(r"^@(\S+)", tree_text, re.M)


def input_refs(tree_text):
    return re.findall(r"^@(\S+) \[?(?:textField|secureTextField|textfield|securetextfield|search|textarea)\b",
                      tree_text, re.M)


ASSERT_RE = re.compile(r"\b(should|shouldn't|expect|expects|verify|verifies|assert|ensure|make sure|check that)\b"
                       r"|^\s*(i|we)\s+(can\s+)?see\b", re.I)
SCROLL_RE = re.compile(r"\b(scroll|swipe)s?\b.*?\b(up|down|left|right)\b", re.I)
TYPE_RE = re.compile(r"^\s*(?:(?:i|we|the user)\s+)?(enter|type|fill|input|write|set|put|paste|provide|supply|key in)s?\b"
                     r"|\b(?:in|into)\s+(?:the\s+)?[\w\s-]{0,40}\b(?:field|box|input|textbox|text field)\b", re.I)
UNQUOTED_VALUE_RE = re.compile(r"^\s*(?:(?:i|we|the user)\s+)?(?:enter|type|input|write|put|paste|provide|supply|key in)s?\s+"
                               r"(\S+)\s+(?:in|into)\s+the\b", re.I)
# "I tap the clear button in the email field" names a field but types nothing.
NOT_TYPING_RE = re.compile(r"^\s*(?:(?:i|we|the user)\s+)?(?:tap|click|press|touch|select|choose|open|clear|focus)s?\b", re.I)


def is_type_step(step):
    return bool(TYPE_RE.search(step)) and not NOT_TYPING_RE.search(step)


def typed_literal(step):
    """The quoted value a type step spells out, if any. `fill "F" with "v"` puts the value second."""
    quoted = re.findall(r'"([^"]*)"', step)
    if not quoted:
        m = UNQUOTED_VALUE_RE.search(step)
        return m.group(1) if m else None
    if re.search(r"\b(fill|set)\b", step, re.I) and len(quoted) >= 2:
        return quoted[-1]
    if re.search(r"\b(fill|set)\b", step, re.I):
        return quoted[0] if re.search(r'\b(with|to)\s+"', step, re.I) else None
    return quoted[0]


def picked(raw):
    """The ref in a model's answer, or None."""
    obj = first_json_object(raw)
    if obj is None:
        m = re.search(r"@(e\d+)", strip_think(raw))
    else:
        m = re.fullmatch(r"@?([A-Za-z]*\d+)", str(obj.get("r") or obj.get("ref") or "").strip())
    return m.group(1) if m else None


def decide_tree(body):
    step = str(body.get("step") or "").strip()
    tree_text = str(body.get("tree_text") or "")
    if not step:
        return {"action": "none", "raw": "", "error": "empty step"}
    if ASSERT_RE.search(step):
        return {"action": "assert", "assertion": {"kind": "freeform", "statement": step}, "raw": ""}
    m = SCROLL_RE.search(step)
    if m:
        return {"action": "scroll", "text": m.group(2).lower(), "raw": ""}
    refs, inputs = tree_refs(tree_text), input_refs(tree_text)
    if not refs:
        return {"action": "none", "raw": "", "error": "empty tree"}

    def run():
        HOST.ensure(TREE_MODEL)
        if is_type_step(step):
            literal = typed_literal(step)
            if not inputs:
                return "type", literal, ""
            raw = HOST.generate(tree_type_messages(tree_text, step, body.get("notes"),
                                                   list(body.get("history") or []), literal),
                                [], 96, schema=type_schema(inputs, literal))
            return "type", literal, confirmed(raw, inputs)
        raw = HOST.generate(tree_tap_messages(tree_text, step), [], 24, schema=tap_schema(refs))
        return "tap", None, confirmed(raw, refs)

    def confirmed(raw, allowed):
        ref = picked(raw)
        if ref not in allowed:
            return raw
        answer = HOST.generate(confirm_messages(tree_text, step, ref), [], 16, schema=YESNO_SCHEMA)
        if str((first_json_object(answer) or {}).get("answer", "")).lower() == "yes":
            return raw
        return json.dumps({"r": "none", "rejected": ref})

    action, literal, raw = HOST.submit(run)
    obj, ref = first_json_object(raw) or {}, picked(raw)
    if ref not in (inputs if action == "type" else refs):
        return {"action": "none", "raw": raw.strip()[-200:]}
    out = {"action": action, "ref": ref, "raw": raw.strip()[-200:]}
    if action == "type":
        text = literal if literal is not None else obj.get("t")
        if not isinstance(text, str) or text == "" and literal is None:
            return {"action": "none", "raw": raw.strip()[-200:]}
        out["text"] = text
    return out


def decode_image(b64, max_side=None):
    from PIL import Image

    try:
        data = base64.b64decode(b64, validate=False)
        # Screenshots are PNG or JPEG. Pillow's other readers have had more faults, so nothing reaches them.
        image = Image.open(io.BytesIO(data), formats=("PNG", "JPEG"))
        image.load()
    except (binascii.Error, ValueError, OSError) as e:
        raise BadRequest(f"image_b64 is not a readable image: {e}")
    image = image.convert("RGB")
    original = image.size
    longest = max(original)
    limit = min(max_side or MAX_IMAGE_SIDE, MAX_IMAGE_SIDE)
    if longest > limit:
        ratio = limit / longest
        image = image.resize((max(1, round(original[0] * ratio)), max(1, round(original[1] * ratio))), Image.LANCZOS)
    return image, original


def click_instruction(instruction):
    """Turn a step ('I tap on the Login button') into the benchmark's form ('Click the Login button')."""
    s = instruction.strip().rstrip(".")
    s = re.sub(r"^(?:I|we)\s+", "", s, flags=re.I)
    m = re.match(r"^(?:tap|click|press|touch|select)(?:s|es)?\s+(?:on\s+)?(.+)$", s, re.I)
    if m:
        return f"Click {m.group(1)}"
    if re.match(r'^(the|a|an)\s|^"', s, re.I):
        return f"Click {s}"
    return s


def ground(body):
    instruction = str(body.get("instruction") or "").strip()
    if not instruction or not body.get("image_b64"):
        raise BadRequest("instruction and image_b64 are required")
    image, (w, h) = decode_image(body["image_b64"])
    w = float(body.get("width") or w)
    h = float(body.get("height") or h)

    def run():
        HOST.ensure(VISION_MODEL)
        return HOST.generate(ground_messages(click_instruction(instruction)), [image], 48)

    raw = HOST.submit(run)
    xy = parse_xy(raw, 999)  # MAI-UI answers in coordinates normalised to 0-999
    if xy is None or not (0 <= xy[0] <= 1.001 and 0 <= xy[1] <= 1.001):
        return {"x": None, "y": None, "raw": raw.strip()[-200:]}
    return {"x": round(xy[0] * w, 1), "y": round(xy[1] * h, 1), "raw": raw.strip()[-200:]}


def visible(body):
    """/ground always points somewhere, even when told it may decline. Asked separately, the same model knows better."""
    step = str(body.get("step") or "").strip()
    if not step or not body.get("image_b64"):
        raise BadRequest("step and image_b64 are required")
    image, _ = decode_image(body["image_b64"], VISIBLE_IMAGE_SIDE)

    def run():
        HOST.ensure(VISION_MODEL)
        return HOST.generate(visible_messages(step), [image], 16, schema=YESNO_SCHEMA)

    raw = HOST.submit(run)
    answer = str((first_json_object(raw) or {}).get("answer", "")).lower()
    return {"visible": answer == "yes", "raw": raw.strip()[-200:]}


def judge(body):
    statement = str(body.get("statement") or "").strip()
    if not statement:
        raise BadRequest("statement is required")
    tree_text = str(body.get("tree_text") or "")
    image = decode_image(body["image_b64"])[0] if body.get("image_b64") else None
    if image is None and not tree_text:
        raise BadRequest("tree_text or image_b64 is required")

    images = [image] if image else []

    def run():
        # A pass needs two differently framed questions to agree: one small model alone passed 6 of 12 false claims.
        HOST.ensure(TREE_MODEL)
        first = HOST.generate(judge_yesno_messages(statement, tree_text, image is not None), images, 16,
                              schema=YESNO_SCHEMA)
        if str((first_json_object(first) or {}).get("answer", "")).lower() != "yes":
            return first, None
        # The second look reads the picture alone when there is one (tree text when there is not).
        second = HOST.generate(judge_messages(statement, "" if image else tree_text, image is not None), images, 96,
                               schema=JUDGE_SCHEMA)
        return first, second

    first, second = HOST.submit(run)
    if second is None:
        return {"passed": False, "reason": "the screen does not clearly show this", "raw": first.strip()[-300:]}
    obj = first_json_object(second) or {}
    passed = obj.get("passed")
    if not isinstance(passed, bool):
        # Unreadable output never counts as a pass.
        return {"passed": False, "reason": "model output was not understood", "raw": second.strip()[-300:]}
    reason = str(obj.get("reason") or "")
    if not passed:
        reason = f"a second check disagreed: {reason}"
    return {"passed": passed, "reason": reason, "raw": second.strip()[-300:]}


def warm(body):
    """Every step asks the tree model before the vision model, so warming only one would move the wait to the other."""
    models = [VISION_MODEL, TREE_MODEL] if KEEP_MODELS >= 2 else [VISION_MODEL]
    for model in models:
        HOST.submit(HOST.ensure, model)
    return {"loaded": [short_name(m) for m in models]}


# ---------------------------------------------------------------------------------------------------------------
# HTTP

class BadRequest(Exception):
    pass


ACTIVITY = {"last": time.time(), "in_flight": 0}
ACTIVITY_LOCK = threading.Lock()


def log(message):
    print(f"[{time.strftime('%H:%M:%S')}] {message}", file=sys.stderr, flush=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "ModelSidecar/0.1"

    def log_message(self, *args):
        pass  # request bodies can hold test data; only our own summary lines are logged

    def reply(self, status, obj):
        data = json.dumps(obj).encode()
        try:
            self.send_response(status)
            if getattr(self, "nonce", None):
                proof = hmac.digest(TOKEN, f"response:{self.nonce}:{status}:".encode() + data, "sha256")
                self.send_header("X-Sidecar-Proof", proof.hex())
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def local_only(self):
        """Refuse browser-originated and DNS-rebound requests."""
        host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
        if self.headers.get("Origin") or host not in ("127.0.0.1", "localhost"):
            self.reply(403, {"error": "local clients only"})
            return False
        nonce = self.headers.get("X-Sidecar-Nonce", "")
        auth = self.headers.get("Authorization", "")
        message = f"request:{nonce}:{self.command}:{self.path}".encode()
        expected = "Bearer " + hmac.digest(TOKEN, message, "sha256").hex()
        if (not TOKEN or not re.fullmatch(r"[a-fA-F0-9-]{32,36}", nonce)
                or not auth.isascii() or not hmac.compare_digest(auth, expected)):
            self.reply(401, {"error": "authentication required"})
            return False
        self.nonce = nonce
        return True

    def do_GET(self):
        if not self.local_only():
            return
        if self.path != "/health":
            return self.reply(404, {"error": "not found"})
        self.reply(200, {"ok": True, "service": SERVICE, "pid": os.getpid(),
                         "loaded_model": short_name(HOST.model_id) if HOST.model_id else None,
                         "tree_model": short_name(TREE_MODEL), "vision_model": short_name(VISION_MODEL),
                         "constrained": CONSTRAIN, "last_load": HOST.last_load})

    def do_POST(self):
        if not self.local_only():
            return
        if "application/json" not in (self.headers.get("Content-Type") or ""):
            return self.reply(415, {"error": "Content-Type must be application/json"})
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = -1
        if not 0 <= length <= MAX_BODY:
            return self.reply(413, {"error": "bad Content-Length"})
        raw_body = self.rfile.read(length)
        if self.path == "/shutdown":
            self.reply(200, {"ok": True})
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        fn = {"/tree": decide_tree, "/ground": ground, "/visible": visible, "/judge": judge, "/warm": warm}.get(self.path)
        if fn is None:
            return self.reply(404, {"error": "not found"})
        with ACTIVITY_LOCK:
            ACTIVITY["in_flight"] += 1
        t0 = time.time()
        try:
            try:
                body = json.loads(raw_body or b"{}")
            except ValueError:
                raise BadRequest("body is not JSON")
            if not isinstance(body, dict):
                raise BadRequest("body must be a JSON object")
            out = fn(body)
            out["latency_ms"] = round((time.time() - t0) * 1000, 1)
            log(f"{self.path} {out['latency_ms']} ms {out.get('action', '')}")
            self.reply(200, out)
        except BadRequest as e:
            self.reply(400, {"error": str(e)})
        except Exception as e:
            traceback.print_exc()
            self.reply(500, {"error": f"{type(e).__name__}: {e}"})
        finally:
            with ACTIVITY_LOCK:
                ACTIVITY["in_flight"] -= 1
                ACTIVITY["last"] = time.time()


def idle_watch(server, idle_exit_s):
    """A reused server outlives the run that started it; leave when nobody has asked for a while."""
    while True:
        time.sleep(min(30, max(1, idle_exit_s)))
        with ACTIVITY_LOCK:
            idle = ACTIVITY["in_flight"] == 0 and time.time() - ACTIVITY["last"] > idle_exit_s
        if idle:
            log(f"idle for {idle_exit_s} s, exiting")
            server.shutdown()
            return


def watch_parent(pid):
    # A new host cannot use this launch's credentials. Release the port when our host exits.
    while os.getppid() == pid:
        time.sleep(0.1)
    os._exit(0)


class Server(ThreadingHTTPServer):
    def server_bind(self):   # not HTTPServer's own: it looks up this machine's name, which takes many seconds on some networks
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=int(os.environ.get("SIDECAR_PORT", "8765")))
    parser.add_argument("--idle-exit", type=int, default=int(os.environ.get("SIDECAR_IDLE_EXIT", "900")),
                        help="exit after this many idle seconds (0 = never)")
    parser.add_argument("--preload", choices=["tree", "vision"], help="load a model at start-up")
    parser.add_argument("--setup-download", action="store_true", help="allow downloads for --preload and exit without serving")
    args = parser.parse_args()
    if args.setup_download:
        if not args.preload:
            parser.error("--setup-download requires --preload")
        os.environ["HF_HUB_OFFLINE"] = "0"
        HOST.submit(HOST.ensure, TREE_MODEL if args.preload == "tree" else VISION_MODEL, timeout=1800)
        return 0
    if not TOKEN:
        parser.error("SIDECAR_TOKEN is required")
    if "SIDECAR_PARENT" in os.environ:
        threading.Thread(target=watch_parent, args=(int(os.environ["SIDECAR_PARENT"]),), daemon=True).start()
    try:
        server = Server(("127.0.0.1", args.port), Handler)
    except OSError as e:
        log(f"cannot listen on 127.0.0.1:{args.port}: {e}")
        return 1
    server.daemon_threads = True
    if args.idle_exit > 0:
        threading.Thread(target=idle_watch, args=(server, args.idle_exit), daemon=True).start()
    if args.preload:
        threading.Thread(target=HOST.submit, args=(HOST.ensure, TREE_MODEL if args.preload == "tree" else VISION_MODEL),
                         daemon=True).start()
    log(f"listening on 127.0.0.1:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
