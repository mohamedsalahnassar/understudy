# Models and lanes

A step goes to the cheapest method that can resolve it.

| Lane | What | Model | Used for |
|---|---|---|---|
| **L0** memory | Replays what passed before | none | Any remembered step |
| **L0h** heuristic | Matches phrasebook wording against the screen | none | [Phrasebook steps](playbooks.md#steps-that-need-no-model) |
| **L1** tree | Small model reads the UI element list and picks one | Qwen3-VL-2B (local) | Free wording |
| **L2** vision | Model looks at the screenshot and picks a point | MAI-UI-2B (local) | Targets the element list cannot resolve |
| **L3** judge | Decides a free-form claim | Qwen3-VL-2B (local) | `Then` steps that are not exact checks |
| **L4** planner | A stronger model interprets the step | ChatGPT, `frontier` and `auto` only | Last resort |

Simple checks (`I should see "X"`) are decided from the UI elements, with no model.

The local judge says "yes" only if two differently worded questions agree, because one small model alone passed
false claims in testing. It can therefore reject a true claim.

## Which policy uses which model

| Policy | L1 | L2 | L3 | L4 |
|---|---|---|---|---|
| `offline` | – | – | – | – |
| `local` (default) | Qwen | MAI-UI | Qwen | – |
| `frontier` | ChatGPT | ChatGPT | ChatGPT | ChatGPT |
| `auto` | Qwen, then ChatGPT | MAI-UI, then ChatGPT | Qwen; ChatGPT only if Qwen **fails to run** | ChatGPT |

A "no" from the local judge is final: `auto` never asks a second model for a "yes".

The frontier model is `gpt-6.3-astra` at low reasoning effort, called once per question through `codex exec`, with
tools and web search disabled. If the `claude` CLI is installed, checks under `frontier` (and under `auto` when the local
judge fails) go to Claude Haiku 5.5 at medium effort first, with Codex behind it; set `UNDERSTUDY_CLAUDE` to point at
another binary. Choosing other models or providers is on the [roadmap](../ROADMAP.md).

## Exploring

[Exploring an app](explore-with-an-agent.md) uses the model of your own coding agent, on your plan with its provider. Understudy calls no model for it.
A project with `modelPolicy: local` or `offline`, or an org policy with that cap, refuses it.

## Measured accuracy and speed

The local models picked the right element 17 times out of 19 from the element list (0.4 s) and 19 out of 19 on the screenshot (1.2 s), on
Apple's own iOS apps. That is a small sample. All numbers, and how they were measured, are in [Benchmarks](../benchmarks.md).

## What a local "yes" needs

The local judge passes too many false claims to be believed alone ([numbers](../benchmarks.md#judging-free-form-checks)).

1. Counts ("3 items") and absences ("there is no …") are settled from the screen's elements when they can answer.
2. A quoted text that neither the elements nor on-device OCR show fails without asking a model.
3. A local "yes" counts only if the elements or the text on the screenshot also name what the claim is about, or the texts the
   model quoted as its evidence are really there.
   Otherwise the step fails with `could not verify`. Quoting a text from the screen in the check avoids that.
4. `"A" is above / below / left of / right of "B"` is decided by where the two sit on screen, not by the model. A count
   counts when the model names every item and they are all on screen.

## How fast a step that needs sight is

Measured on an iPhone 17 simulator, 14 taps described only by their look ("the globe symbol at the bottom"), `--policy local`:

- The models start loading when the run starts, if any step has no memory to replay (also with `--no-memory`), so the first
  step doesn't wait for the load. A replay with memory for every step never starts them.
- A step that describes a look skips the tree model (nothing to read there), and the tree model isn't asked twice on a screen where
  it already found nothing in the same run.
- The "is it there?" check is skipped when the point lands on an element whose name fits the step; otherwise it runs, on a
  smaller picture (640 px, 0.6 s instead of 1.0 s, same answers on the abstention set).
- Typical step: about 2.4 s (grounding 1.1 s, check 0.6 s, settle 0.5 s). Steps whose target is named ("Login") need no check.

## How to choose

| Your case | Policy |
|---|---|
| CI on phrasebook playbooks | `offline` |
| Free wording, data must stay on the Mac | `local` |
| Free wording that local models get wrong, and screens may be shared with OpenAI and Anthropic | `frontier` or `auto` |

Then run a second time: most steps replay from memory whatever model taught them. A `Then` step that only states an
outcome goes straight to the judge (L3), without asking L1.

## Licences

Understudy itself is [MIT](../../LICENSE). Both local models are published under Apache-2.0, which allows to pass them on, also changed, with the licence and a note of what was changed. We do that in our release
[`models-1`](https://github.com/mohamedsalahnassar/understudy/releases/tag/models-1), so that they install in one step. Each archive holds `LICENSE` and `NOTICE.md`.

| Model | From | Licence | Changed |
|---|---|---|---|
| Qwen3-VL-2B-Instruct, 4-bit | [Qwen](https://huggingface.co/Qwen/Qwen3-VL-2B-Instruct), converted by [mlx-community](https://huggingface.co/mlx-community/Qwen3-VL-2B-Instruct-4bit) | Apache-2.0, on both model cards | by mlx-community: converted to MLX, 4-bit. By us: nothing |
| MAI-UI-2B, 4-bit | [Tongyi-MAI](https://huggingface.co/Tongyi-MAI/MAI-UI-2B) | Apache-2.0, on the model card | by us: converted to MLX, 4-bit |
| ChatGPT, Claude | | your plan's terms | |

The makers of the models have nothing to do with Understudy. The Python packages in `sidecar/requirements.txt` have licences of their own, which we have not reviewed one by one. This is not legal advice.
