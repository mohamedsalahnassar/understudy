# Every connection it can make

Every way the engine or a child process it starts can leave the Mac, where the egress gate is asked, and what a
locked org policy decides. "The app under test" is out of scope: the simulator and the app itself run
outside the engine.

The gate is `PolicyEgressGate` (`Sources/GovernanceKit/Egress.swift`). With no org policy there is no gate: nothing is
asked, nothing is recorded, and nothing changes. With a policy, every attempt is appended to
`<run dir>/egress.jsonl` (outside a run: `<project>/.understudy/egress.jsonl` for `memory sync` and `review export`)
and the run result gets `egress: {attempted, blocked, allowed}`.

## Paths that can leave the Mac

| # | Path | Where it connects or spawns | Gate | Channel / destination | Locked policy decides |
|---|------|-----------------------------|------------------|-----------------------|-----------------------|
| 1 | Codex CLI, cloud lane (`codex exec`) | `Sources/ModelKit/CodexCLIProvider.swift` `process.run()` | `CodexCLIProvider.swift` | process `codex` | allowed only if `modelPolicy` is frontier/auto **and** `codex` is in `approvedProviders`. `Factory.lanes` (`Sources/Engine/Factory.swift`) also refuses `frontier` and drops `auto` to `local` when Codex is not approved |
| 2 | Claude CLI, frontier judge (`claude -p`) | `Sources/ModelKit/ClaudeCLIProvider.swift` | `ClaudeCLIProvider.swift` | process `claude` | as Codex, with `claude` in `approvedProviders`; `Factory.frontierJudge` skips it when not approved |
| 3 | MLX sidecar (local models): starting or reusing `sidecar/server.py` | `Sources/ModelKit/MLXSidecar.swift` `p.run()` | `MLXSidecar.swift` (before the reuse probe) | process `mlx-sidecar` | allowed when `modelPolicy` is local or above. The server listens on 127.0.0.1 only and sets `HF_HUB_OFFLINE=1` at import (`sidecar/server.py`) |
| 3b | MLX sidecar requests | `MLXSidecar.swift` `session.data` | `MLXSidecar.swift` | http `http://127.0.0.1:<port>/…` | allowed by `loopback` (the base URL is hard-coded to 127.0.0.1, `MLXSidecar.swift` `base`). The `/health` polls during start-up go through the same `send`, so each is recorded |
| 4 | OpenAPI tool calls (ToolKit) | `Sources/ToolKit/OpenAPIAdapter.swift` | `OpenAPIAdapter.swift` | http, the request URL (query stripped in the log) | host must match `egressAllow` (`loopback`, host globs, `*`). The shop fixture at 127.0.0.1:8790 passes under `loopback` |
| 5 | MCP stdio servers (ToolKit), started when the catalogue lists its tools | `Sources/ToolKit/MCPAdapter.swift` (in `MCPClient.init`) | `MCPAdapter.swift` | mcp, the command | a child process can reach the network by itself and no in-process allowlist can fence it, so it is refused unless `egressAllow` holds `process:<name glob>` (e.g. `process:python3`) or `*` |
| 6 | Script tools (ToolKit) | `Sources/ToolKit/Adapters.swift` `ProcessRunner.run("/bin/sh", …)` | `Adapters.swift` | process, the command line (gate looks at the first word) | as MCP servers |
| 7 | OTLP trace export (`--otlp-endpoint`) | `Sources/ReportKit/OTelExport.swift` `URLSession.shared` | `OTelExport.swift` (recorded); `OTelExport.check` also refuses early, without recording, so `run`/`report` stop before anything runs | otlp, the endpoint | collector host must match `egressAllow`. Runs in the **CLI process**, after the run |
| 8 | `memory sync` (git clone/fetch/push of a shared-memory branch) | `Sources/Engine/TeamSync/MemorySyncGit.swift` clone, fetch, push | `MemorySyncGit.swift` | git, the repo path or URL | local paths and `file://` allowed (no network); anything else needs `allowRemoteSync`. CLI process |
| 9 | `review export --open-pr` (git push + `gh pr create`) | `Sources/Engine/TeamSync/ReviewExport.swift` push, gh | `ReviewExport.swift` (both checked, either refusal stops it) | git origin URL; process `gh` | `gh` always talks to GitHub: needs `allowRemoteSync`; a non-local origin needs it too. Without `--open-pr` nothing is pushed. CLI process |
| 10 | `scripts/setup-models.sh` downloads (packages from PyPI; the models from this project's release on GitHub, or from `UNDERSTUDY_MODELS_FROM`; `uv` from its own release on GitHub if this Mac has neither it nor Python 3.12) | `scripts/setup-models.sh` | `setup-models.sh` asks `understudy policy check modelDownload <host>` for pypi.org and the host of the models | modelDownload | refused unless the host matches `egressAllow`. Install from an internal mirror or an offline bundle instead. The script runs only when someone runs it; the engine never downloads |
| 10b | `sidecar/server.py --setup-download` sets `HF_HUB_OFFLINE=0` (`server.py`) | manual flag only | — | — | nothing in Sources/ or scripts/ passes `--setup-download` ; the engine starts the server with `-I server.py --port N` only (`MLXSidecar.swift`) |
| 10c | The stub server passes calls it has no answer for to `stubs.upstream` | `Sources/Engine/StubServer.swift` | `StubServer.swift` (component `Engine.StubServer`), before each call | http, the upstream address | host must match `egressAllow`; the app gets a 502 otherwise. Without `upstream` nothing is passed on. The server itself listens on 127.0.0.1 only |
| 11 | 1Password CLI for `secret://op/…` tool secrets (`op read`) | `Sources/ToolKit/Secrets.swift` `ProcessRunner.run` | `Secrets.swift` | process `op` (component `ToolKit.SecretResolver`) | `op` talks to 1Password's servers, so it is refused unless `egressAllow` holds `process:op` or `*`. Keychain and env secrets stay allowed (local) |
| 12 | HTTP redirects on OpenAPI and OTLP requests | `OpenAPIAdapter.swift`, `OTelExport.swift` (`delegate:`) | `EgressRedirectGuard` in `Sources/GovernanceKit/Egress.swift` | http / otlp, the redirect target | each redirect target is checked and recorded like a first request; a blocked target cancels the redirect, so an allowed host cannot bounce a request elsewhere |
| 13 | iOS test helper: `xcodebuild` builds and runs our own UI test (`companion/ios`) on the simulator; the engine talks to it over a plain socket | `Sources/DeviceKit/IOSTestHelper.swift` (`build`, `start`; `exchange` for the socket) | `IOSTestHelper.start`, through `Factory.deviceProvider` | process `ios-test-helper` | allowed under every cap (our own child). Both ends use 127.0.0.1 only. What `xcodebuild` itself may contact was not measured |

### What "a lock that allows them" means for child processes

`OrgPolicy` has no field for child processes, so the rule is derived from the existing fields (documented in
[the guide](../guide/organisations.md)): model CLIs from `modelPolicy` + `approvedProviders`; the sidecar from `modelPolicy`; `git`
remotes and `gh` from `allowRemoteSync`; every other child (MCP servers, script tools) only by an explicit
`process:<name>` entry in `egressAllow` (or `*`).

## Considered and ruled out

| Path | Why it is not egress (or not ours) |
|------|-------------------------------------|
| `xcrun simctl …` (DeviceKit `Shell.swift`) | talks to CoreSimulator on this Mac |
| `adb` (DeviceKit `AndroidADBDriver.swift`, `AndroidCompanion.swift`) and the Android emulator (`AndroidADBProvider.swift`) | adb server on 127.0.0.1:5037 and a USB or emulator device. A phone paired over Wi-Fi adb would be network traffic to that phone; not gated in this release (the device is part of the test setup, like the simulator) |
| `/usr/bin/open` (review page) | opens a page served on 127.0.0.1 in the browser |
| `UnderstudyMCP/CommandLineTool.swift` | starts our own CLI, which enforces the policy |
| Doctor: `xcodebuild -version`, `codesign -dv`, `<python> --version`, `codex --version` (`DoctorCommand.swift`) | print versions. `codex --version` is not gated: it is a version print the user runs by asking for `doctor`; no model request is made |
| `scripts/fetch-subjects.sh` | developer script that clones demo apps into `vendor/`; not part of the product or a run |

## Proof that the gate holds

`Tests/EngineTests/EgressPlantedTests.swift` plants one attempt per path above (1-10; path 11 is in the second test below, path 12 in `redirectsAreCheckedAndBlockedTargetsCancelled` in `Tests/GovernanceKitTests/PolicyLockTests.swift`) under one locked policy
(offline, `loopback` only, no remote sync). Each would-be child is a script that leaves a marker file if it ever
runs, each HTTP destination is unresolvable. Result: 10 paths, 11 attempts, 11 blocked, 0 allowed,
0 executed. `testToolSourcesCannotBorrowTheEngineNames` adds script tools named `codex`, `mlx-sidecar`, `git`, `gh`, an MCP server named `claude` and a `secret://op` secret, under a frontier lock with remote sync allowed: 6 attempts, 6 blocked, 0 executed. `scripts/zero-egress.sh` checks real runs from outside, in a macOS sandbox.
