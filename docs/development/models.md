# Models and the model server

Code: `Sources/ModelKit/` and `sidecar/`. `Sources/Engine/Factory.swift` picks the providers from the model policy. What a user needs to know is in the
[guide](../guide/models.md), the measurements are in [Benchmarks](../benchmarks.md).

| Policy | From the element list (L1) | From the screenshot (L2) | Judge (L3) |
|---|---|---|---|
| `offline` | – | – | – |
| `local` | Qwen3-VL-2B | MAI-UI-2B | Qwen3-VL-2B |
| `auto` | Qwen, then Codex | MAI-UI, then Codex | Qwen; the cloud only if it fails to run |
| `frontier` | Codex | Codex | Claude if installed, else Codex |

`HeuristicDecider` needs no model and always goes first. The wording it reads is in
[`step-phrasebook.md`](../../skills/understudy-import/references/step-phrasebook.md); change both together.

The models are in the support folder under `models/`, installed by `scripts/setup-models.sh` from the release `models-1`. `scripts/model-lock.py` packs that release from the models on this Mac and writes
`config/models.lock.json`; publishing is [by hand](releasing.md#new-models).

## The model server

`sidecar/server.py` (Python, [mlx-vlm](https://github.com/Blaizzy/mlx-vlm)) is started when a run first needs a local model, and exits with its parent or after 15 idle minutes.
It listens on `127.0.0.1:8765`, wants a token made for each start, refuses browsers and other host names, never downloads anything while serving,
and doesn't log requests.

| Endpoint | Body | Answer |
|---|---|---|
| `GET /health` | | `{ok, loaded_model, tree_model, vision_model, …}` |
| `POST /tree` | `{step, tree_text, history?, notes?}` | `{action, ref?, text?, assertion?, raw, latency_ms}` |
| `POST /ground` | `{instruction, image_b64, width?, height?}` | `{x, y, raw, latency_ms}` in pixels, or nulls |
| `POST /visible` | `{step, image_b64}` | `{visible, raw, latency_ms}`: is the target on the picture at all? |
| `POST /judge` | `{statement, tree_text?, image_b64?}` | `{passed, reason, raw, latency_ms}` |
| `POST /warm`, `POST /shutdown` | `{}` | loads the models ahead; stops the server |

With 16 GB of memory or more, both models stay loaded. Smaller Macs hold one and swap.

## Why a model's answer is not simply believed

Small models nearly always point at something, also when the target isn't on screen, and they agree with false claims too easily. So:

1. **Element list.** The answer is limited by a grammar to elements that exist, or "none". Every pick is then put to the model again as a yes/no question, and its name must share a telling word with
   the step (`TargetCheck`).
2. **Screenshot.** If the element under the point doesn't fit the step by name, the model is asked whether the target is on the picture at all.
3. **Judge.** Two differently worded questions must agree, and the elements or the text on the screenshot must back the claim (`ClaimEvidence`).
   Counts, absences and positions are settled without the model where that is possible.

The word lists are English. In other languages most picks from the element list are rejected and the vision model decides.

## Cloud models

`CodexCLIProvider` runs one `codex exec` per question, with a JSON schema for the answer, no tools, no web search, a read-only sandbox and an empty folder. `ClaudeCLIJudge` runs `claude -p`
the same way. Both use the sign-in of that program; Understudy never reads the credentials.

## Settings for development

`UNDERSTUDY_PYTHON`, `UNDERSTUDY_SIDECAR` (path of `server.py`), `UNDERSTUDY_SIDECAR_PORT`, `UNDERSTUDY_CODEX`, `UNDERSTUDY_CLAUDE`; for the server `SIDECAR_TREE_MODEL`, `SIDECAR_VISION_MODEL`,
`SIDECAR_CONSTRAIN=0`, `SIDECAR_IDLE_EXIT` (seconds), `SIDECAR_KEEP_MODELS` (1 or 2). Log: `~/Library/Application Support/Understudy/sidecar.log`.

Tests against real models are off unless you ask:

```bash
UNDERSTUDY_LIVE_MODELS=1 swift test --filter LiveSidecarTests
UNDERSTUDY_LIVE_CODEX=1 swift test --filter LiveCodexTests      # one call on your ChatGPT plan
```
