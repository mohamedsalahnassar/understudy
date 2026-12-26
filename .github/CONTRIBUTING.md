# Contributing

Thank you for looking here. Bug reports from apps we have never seen are the most useful thing you can give this project, followed by fixes, docs and ideas.

- **Found a bug?** [Open an issue](https://github.com/mohamedsalahnassar/understudy/issues/new/choose). The failing step, its message and `understudy doctor` usually say enough.
- **Have a question or an idea?** [Start a discussion](https://github.com/mohamedsalahnassar/understudy/discussions).
- **Found a security problem?** Don't open an issue. See [SECURITY.md](SECURITY.md).
- **Want to write code?** For anything bigger than a small fix, open an issue first, so that nobody works for nothing. [`good first issue`](https://github.com/mohamedsalahnassar/understudy/labels/good%20first%20issue) is a good place to start.

## Set up

You need a Mac with Apple silicon and Xcode 27 (Swift 6.4 is what is tested). For the device checks, an iOS simulator or an Android emulator.

```bash
git clone https://github.com/mohamedsalahnassar/understudy && cd understudy
swift build
swift run understudy doctor
```

Only if you work on it: `companion/android/build.sh` builds the Android companion (needs a JDK 17 or later, Android build tools 37 and platform 37), and `scripts/setup-models.sh` installs the local models.

[Architecture](../docs/development/architecture.md) is the place to start reading. The [documentation index](../docs/README.md) lists the rest.

## Test

```bash
swift test                                   # no device needed, about half a minute after the build
scripts/gen-design.py --check                # generated files are up to date
scripts/rebrand.sh --check
scripts/check-links.py                       # links in the documentation
(cd sidecar && python3 -m unittest test_server)   # the model server, without a model
```

CI runs the same five. If you changed a driver, the engine or the helpers, also run the [checks on real devices](../docs/development/acceptance.md) that fit, and say in the pull request which ones.

## Send a change

1. Fork, and branch from `main`.
2. Keep it to one thing. A bug fix comes with a test that fails without it.
3. Add a line under *Unreleased* in [CHANGELOG.md](../CHANGELOG.md) if a user would notice the change.
4. Open the pull request. The title should say what changes for the user; the text, why.

### What will be asked of it

- **A check is never healed.** Nothing may make a failing `Then` step pass, or make a test weaker without a person's say.
- **`offline` and `local` send nothing.** A new path that can leave the Mac goes through the egress gate, gets a test, and a line in the [inventory](../docs/development/egress-inventory.md).
- **The action guard comes before the driver.** No shortcut around it.
- **Files stay readable.** `result.json`, `events.jsonl` and playbooks only gain optional fields.
- **No code or pictures of other people's apps** in the repository. `scripts/fetch-subjects.sh` downloads what the checks need.
- **No secrets, personal data or local paths** in fixtures, logs or screenshots.
- **The name and the colours aren't hard-coded**: use `Brand` and `design/tokens.json`.

### Style

Two spaces, lines up to about 140 characters, short names in short scopes. Comments say why, not what. The documentation uses plain words and short sentences, and says what doesn't work as clearly as what does.

### With an AI agent

Welcome; much of this project was written that way. [AGENTS.md](../AGENTS.md) is for your agent. You are responsible for what you send: read it, run it, and say in the pull request that an agent helped.

## Licence

By contributing you agree that your contribution is published under the [MIT licence](../LICENSE). There is nothing to sign.
