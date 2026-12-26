"""A18: the run folder holds well-formed Allure results, and an OTLP trace whose spans, tool spans included, carry the
trace id the run sent to its tools."""
import json
import pathlib
import re
import sys
import uuid

run = pathlib.Path(sys.argv[1])
results = list((run / "allure-results").glob("*-result.json"))
if not results:
    sys.exit("expected: Allure result files")


def attachments(node):
    yield from node.get("attachments", [])
    for step in node.get("steps", []):
        yield from attachments(step)


for f in results:
    r = json.loads(f.read_text())
    uuid.UUID(r["uuid"])
    if not r.get("name") or r.get("status") not in ("passed", "failed", "broken", "skipped") or r["stop"] < r["start"]:
        sys.exit(f"invalid Allure result {f.name}")
    for a in attachments(r):
        if not (run / "allure-results" / a["source"]).is_file():
            sys.exit(f"missing attachment {a['source']}")

spans = [s for rs in json.loads((run / "trace.otlp.json").read_text())["resourceSpans"]
         for ss in rs["scopeSpans"] for s in ss["spans"]]


def walk(node):
    if isinstance(node, dict):
        if node.get("traceparent"):
            yield node["traceparent"]
        for v in node.values():
            yield from walk(v)
    elif isinstance(node, list):
        for v in node:
            yield from walk(v)


sent = list(walk(json.loads((run / "result.json").read_text())))
sent_ids = {t.split("-")[1] for t in sent}
trace_ids = {s["traceId"] for s in spans}
span_ids = {s["spanId"] for s in spans}
tool_spans = [s for s in spans if any("tool" in a["key"] for a in s.get("attributes", [])) or "tool" in s["name"].lower()]
orphans = [t for t in sent if t.split("-")[2] not in span_ids]
print(f"allure results: {len(results)} | spans: {len(spans)}, tool spans: {len(tool_spans)} | tool calls with traceparent: {len(sent)}, "
      f"not in the file: {len(orphans)} | trace ids: {sorted(trace_ids)}")
for s in tool_spans[:3]:
    print("  tool span:", s["name"], s["traceId"])
if len(trace_ids) != 1 or not tool_spans or sent_ids != trace_ids or orphans or not re.fullmatch("[0-9a-f]{32}", min(trace_ids)):
    sys.exit("expected: one trace id, the one sent to the tools, on every span, and a span for every traceparent sent")
