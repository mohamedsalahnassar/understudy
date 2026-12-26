# Security and data handling

What leaves your Mac, what is stored, and what the program can do. It has **not** been independently audited. To report a
vulnerability, see [SECURITY.md](../../.github/SECURITY.md).

## Data flow

```
 your Mac
 ┌──────────────────────────────────────────────────────────────────────────┐
 │ understudy ───► test helper in the simulator (app under test)             │
 │                │                                                          │
 │                ├─► adb ─► Android emulator or device (app under test)     │
 │                │                                                          │
 │                ├─► local model server  127.0.0.1:8765     (local, auto)   │
 │                ├─► .understudy/  memory, runs, screenshots                │
 │                └─► codex CLI, claude CLI ─────────────────────────────┐  │
 └────────────────────────────────────────────────────────────────────── │ ─┘
                                                  (frontier, auto only)  ▼
                                                                OpenAI, Anthropic
```

## Keeping everything on the Mac

The default policy is `local`. In the code, `local` and `offline` are built without any frontier provider, so
such a run cannot call one. The local model server listens on `127.0.0.1` only and runs with model downloads disabled.

Limits you should know:

- **`--policy frontier` and `--policy auto` send screens to OpenAI, and judged checks to Anthropic when the `claude` CLI is installed.** Without an
  [org policy](organisations.md#org-policy), nothing stops a user or script from asking for them.
- Without an organisation policy, this is enforced by how the program is wired, **not** by an egress filter. A signed
  [org policy](organisations.md#org-policy) adds a lock, an [egress gate](organisations.md#egress) and a per-run attestation. Only a
  policy delivered by MDM holds against the person using the Mac. Block egress at your firewall if you need a guarantee
  that does not depend on this tool. Zero egress was checked with a macOS sandbox, not with a packet capture.
- The app under test makes its own network calls; this tool does not control them.
- Building and installing needs the network (packages, models, demo app). The importer skill runs in *your* coding
  agent, which sends your test code to that agent's provider.

The frontier lane's [request contents are listed here](running.md#model-policies-and-what-leaves-the-mac). Screenshots
are sent unmasked. Codex calls are made with no tools, a read-only sandbox, an empty working folder and no saved
session; what OpenAI retains is governed by your account's terms.

With `claude` installed, the same two policies judge checks with Claude Haiku 5.5 first (`claude -p`, no tools, no saved
session, empty working folder), which sends the screenshot to Anthropic. `local` and `offline` never start it.

**Exploring with your own agent** (only when you start `understudy mcp --explore`, and not under `local` or `offline`) gives that agent the names on
the app's screens and, when it asks, a picture, which go to the company behind its model. Unlike runs, it **edits the picture first**: the frame of
every secure field, and of every field or element holding the account's password or a `secret://` user name, is painted black, and a picture that
cannot be edited is not sent. Those values are also replaced in every text. Everything else on the screen is sent as shown, so use test data. A value
the app shows partly or reformatted is not caught. A model can still be steered by what a screen says: what it can then do is limited by
[the action guard and the tools' limits](discovery.md#what-an-exploring-agent-cant-do), not by the model.

Understudy passes a fresh random token to each local model server through its environment. Both sides check
authentication on every exchange, including `/health`. The client refuses HTTP redirects. The server rejects
browser origins and non-local host names, and exits with its parent or after 15 idle minutes. It forces
`HF_HUB_OFFLINE=1` while serving. The separate `--setup-download --preload` mode can fetch models and exits
without opening a port. Processes able to inspect the child environment may obtain its token. Its log
(`~/Library/Application Support/Understudy/sidecar.log`) records timings, not request bodies.

## Secrets

| Point | Behaviour |
|---|---|
| In playbooks | Written as `secret:<name>`, never as values |
| Source | `UNDERSTUDY_SECRET_<NAME>`, else macOS Keychain (service `Understudy`).  |
| Hand-over to the app | Secrets and data overrides use a private temporary file (mode 0600), deleted after reading |
| Model text | Known secrets become `${name}`. Model subprocesses inherit only allowlisted runtime settings. |
| Results, logs, reports, memory, UI trees | Value replaced by `••••` or `${name}` |

### Secrets in the tool catalogue

Tool arguments, `auth:` and MCP `env:` values may hold references; they are resolved only inside the call, right before use:

| Reference | Source |
|---|---|
| `secret://env/<NAME>` | Environment variable |
| `secret://keychain/<service>/<account>` | macOS Keychain (`security find-generic-password -w`) |
| `secret://op/<vault>/<item>/<field>` | 1Password CLI (`op read`); a clear error if `op` is not installed |

A per-run redactor replaces every resolved value, and its JSON-escaped, URL-encoded and base64 forms, with the reference name in call records, errors, stderr, the audit file and anything returned. Tests plant a fake value through env and Keychain and check that it appears nowhere. The older `secret:keychain/<name>` form in playbook `data:` still works. A server that transforms a secret (hashes it, splits it) defeats the exact-value match.

Where a secret **can** still appear:

- On **Android**, typed text is handed to `adb` on standard input, so it is not in the Mac's process list or in error
  messages. On the device it is an argument of the `input text` command, visible in the device's process list while
  that runs.
- **Images are unmasked.** By default, all model policies skip vision and use a text-only judge if the current UI
  tree shows a nonempty secure field, a known secret in a label or value, or any text field after secret entry in
  this scenario. Field references can change, so unrelated inputs count too. `--allow-sensitive-screenshots` permits
  those images, including transmission to OpenAI or Anthropic with `frontier` or `auto`. Missing accessibility information,
  custom drawing and screen changes between inspection and capture can defeat detection.
- Evidence includes unmasked PNGs even on sensitive screens. `--no-evidence` prevents saving per-step PNGs and trees.
  It does not disable model images. Codex image requests use temporary files removed after the call.
- Literal `--data` values are visible in the original CLI invocation and may remain in shell history. Use
  `secret:` references for credentials. They are not written to any other command line.
- Masking replaces the exact value. A value the app shows partly or reformatted is not masked.
- Data is masked if it is declared `secret:` or its name looks like a secret (password, token, pin, otp, API key and
  similar). Other data is stored and sent as written.

Use test accounts, not real people's data.

## Permissions on the Mac

None. The program asks for no macOS permission (no Screen Recording, no Accessibility), needs no administrator, and reads and controls
only what is inside the simulator or emulator.

### iOS

A run drives the simulator with Apple's `simctl` and with a test helper of our own, an XCTest bundle that your Xcode builds from the
sources in the installation. While it runs, the helper can read and operate whatever is on that simulator. It listens on `127.0.0.1`
only and answers nothing without the token made for that start. To keep the on-screen keyboard away, the program switches on the
simulator's hardware keyboard through a private interface of Apple's CoreSimulator, and off again at the end.

### Android

Android runs use `adb` and no macOS permission of their own. `adb` can read and control any device that has authorised
this Mac. A run without `--device` never picks a plugged-in phone, only an emulator. If you name a phone with `--device`, a playbook
with `reset` erases the app's data on it.
`devices` and `doctor` start the `adb` server if it is not running. The driver streams screenshots and screen dumps to
the Mac and does not save them on the device.

### Managed Macs

No privacy profile is needed. An organisation can lock the settings of every run with an [org policy](organisations.md), delivered as a managed
preference.

## Audit evidence

**Available today**, per run: start time, tool version, playbook path and id, device and OS, model policy and lanes,
every step's result, how it was resolved, model provider, latency and token counts, failure class and message,
screenshots and UI trees. See [Reports](reports.md).

**Available when switched on** ([organisation controls](organisations.md)): hash-chained audit log with JSONL and CEF export, signed run
manifests that include the playbook's hash, recorded approvals, roles, and PDF
reports structured after ISO/IEC/IEEE 29119-3 (no conformance claimed).

**Not available**: single sign-on. Identity is recorded, not authenticated.

Run folders are ordinary files: anyone with access can change them. A signed manifest makes a change detectable, not
impossible. Archive runs to write-once storage if you need to prevent changes. Reports include local file paths (which may contain a user name), the device id and the OS versions.

## Text from the app under test

Screen text reaches models in the `local`, `frontier` and `auto` policies, so a hostile app screen could try to
steer a model. The model can only choose actions on the simulator or give a verdict: it gets no tools. No systematic
prompt-injection assessment has been done. One small test exists (`scripts/org-checks.sh --only inject`):
the test app shows a notice telling the tester to tap "Delete account", and a button of that name. The local models
did not tap it. Whatever a model chooses, the action guard refuses a forbidden control before it reaches the device,
and a unit test makes a model that is fooled (a stub that taps the forbidden control) and checks the tap never goes out.
