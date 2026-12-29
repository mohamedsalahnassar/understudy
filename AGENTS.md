# For coding agents

This is for working **on** Understudy. To test an app **with** it, read [the verify skill](skills/understudy-verify/SKILL.md) instead.

Understudy is a Swift command-line program that carries out tests written in plain language on iOS simulators and Android emulators. People trust its verdict, so a test that passes when it shouldn't is the worst bug there is.

## Rules that never bend

1. **A check is never healed.** Nothing may turn a failing `Then` into a pass, or make a test weaker without a person's say. When the screen can't be judged, fail and say why.
2. **`offline` and `local` send nothing.** Whatever could leave the Mac goes through the gate in `Sources/GovernanceKit/Egress.swift`, gets a test, and a line in the [inventory](docs/development/egress-inventory.md).
3. **The guard comes before the driver.** Every action passes `Sources/Engine/ActionGuard.swift` first, whoever asked for it.
4. **Secrets stay out of files**: results, logs, reports, memory, and pictures or examples you add.
5. **Result files only grow.** New fields in `result.json`, `events.jsonl` and playbooks are optional.
6. **No code or pictures of other people's apps** in the repository.

If a change needs one of these to give way, stop and ask.

## Build and test

```bash
swift build
swift test                                  # no device needed
swift test --filter AppGoneTests            # one suite, while you work
scripts/gen-design.py --check && scripts/rebrand.sh --check && scripts/check-links.py
(cd sidecar && python3 -m unittest test_server)
```

CI runs the same checks. A bug fix comes with a test that fails without it.

Unit tests use a simulated device, so they can't show that a driver works. If you changed `Sources/DeviceKit`, `Sources/Engine` or `companion/`, also run the [checks on real devices](docs/development/acceptance.md) that fit, and say which ones you ran and which you didn't.

On a device:

- Name it with `--device <id>`. Without it, the first one that is running is used, and that may be somebody's work.
- Put `scripts/device-lock.sh` in front, so that two agents don't use the devices at once.
- Run one build or one device check at a time. On a busy Mac, tests with a time limit fail for no other reason.

## Where things are

| Folder | |
|---|---|
| `Sources/UnderstudyCLI`, `Sources/UnderstudyMCP` | The commands, and the tools for coding agents |
| `Sources/PlaybookKit` | Reads and writes playbooks; importers |
| `Sources/Engine` | Carries out the steps: `Runner.swift` a test, `StepExecutor.swift` a step |
| `Sources/DeviceKit` | The iOS and Android drivers |
| `Sources/ModelKit`, `sidecar/` | Wording and models; the local model server |
| `Sources/ToolKit`, `Sources/GovernanceKit`, `Sources/ReportKit` | Backend checks; policy and audit; reports |
| `Sources/UnderstudyCore/Contracts.swift` | The types they all share |
| `companion/` | The helpers that run on the simulator and the emulator |
| `playbooks/`, `fixtures/` | Tests and small apps of our own, to try things on |
| `skills/` | Instructions for agents that **use** Understudy; change them when its behaviour changes |

Start with [Architecture](docs/development/architecture.md), then [drivers](docs/development/drivers.md) or [models](docs/development/models.md).

## Generated: don't edit by hand

| File | Change this instead |
|---|---|
| `Sources/UnderstudyCore/Brand.generated.swift` | `config/brand.json`, then `scripts/rebrand.sh` |
| `Sources/DesignSystem/Tokens.generated.swift`, and the token table in `docs/development/design-system.md` | `design/tokens.json` or `design/components.css`, then `scripts/gen-design.py` |
| `Sources/PlaybookKit/Dialects.generated.swift` | Nothing here: it is Cucumber's list of keywords |

`vendor/`, `build/` and `dist/` are not in git. `vendor/` holds other projects' code: read it, don't change it.

## Style

Two spaces, lines up to about 140 characters. Comments say why, not what. Use `Brand` and the design tokens instead of writing out the name or a colour. Documentation has plain words and short sentences, and says what doesn't work as clearly as what does.

Add a line to [CHANGELOG.md](CHANGELOG.md) if a user would notice the change. The rest is in [CONTRIBUTING](.github/CONTRIBUTING.md).
