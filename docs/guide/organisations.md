# Controls for organisations

All of this is optional, free, and off until you switch it on: a signed policy that caps what any run may do, a record of every connection
attempt, an audit log, signed evidence, and roles for reviewing. It was built with regulated companies in mind. **Nobody outside the project
has audited it**, and nothing here is a certification.

## Org policy

An organisation can lock what every run on a Mac may do with one signed file. **No policy anywhere means nothing
changes.** A policy that is present but cannot be trusted (bad signature, no trusted key, unreadable, unknown
`modelPolicy`) refuses every run with exit code 2, until it is fixed or removed.

**Where it is read, first match wins:**
1. Managed preferences: `/Library/Managed Preferences/<bundle id>.plist` (or the per-user folder under it). Key
   `OrgPolicy` holds the signed JSON text, key `OrgPolicyKeys` the trusted public keys. When MDM delivers a policy,
   the two places below are ignored. [`examples/org-policy`](../../examples/org-policy/org-policy.mobileconfig) is a sample profile.
2. `UNDERSTUDY_ORG_POLICY=<file>`. Trusted keys come from `UNDERSTUDY_ORG_POLICY_KEYS` (a folder of `.pub` files, or
   one file), else from `org-policy-keys/` next to the policy file.
3. `~/Library/Application Support/Understudy/org-policy.json`, with `org-policy-keys/` next to it.

(The variable and folder names follow the brand, like every other setting.)

**Making one.** Keep the private key off the runners:

```sh
understudy policy keygen --out ~/secure/policy-keys      # <id>.key (private, mode 600) and <id>.pub
cat > policy.json <<'EOF'
{"version": 1, "organisation": "Example Org", "issuedAt": "2026-12-22T00:00:00Z",
 "modelPolicy": "local", "approvedProviders": [], "egressAllow": ["loopback"],
 "denyActions": ["wire transfer", "*.delete_*"], "requireSignedManifests": true,
 "requireTwoPersonForAssertions": true, "allowRemoteSync": false}
EOF
understudy policy sign --key ~/secure/policy-keys/<id>.key --payload policy.json --out org-policy.json
understudy policy verify --file org-policy.json --keys ~/secure/policy-keys/<id>.pub
```

**What it does:**

| Field | Effect |
|-------|--------|
| `modelPolicy` | The most permissive model policy any run may use: offline < local < frontier = auto. A run that asks for more (`--policy`, MCP `run_playbook`, `RunRequest.policy`) is **lowered to the cap**. It is not refused, so the default `local` still works under an `offline` lock. The run's warnings say what was lowered, and the CLI warns too. |
| `approvedProviders` | Cloud providers allowed when the cap is frontier or auto: `codex`, `claude`. `frontier` without `codex` refuses the run; `auto` without `codex` runs on local models only; the Claude judge is used only if `claude` is listed. |
| `egressAllow` | Where the engine may connect: `loopback` (127.0.0.0/8, ::1, localhost), host globs such as `*.example.internal`, `*` for anything, and `process:<name>` for a child process the lock allows (see Egress). |
| `denyActions` | Extra forbidden-action patterns, merged into the action guard as deny rules (source `org-policy`). They cover UI actions **and tool calls**. |
| `allowRemoteSync` | `memory sync` to a non-local remote and `review export --open-pr` (push and `gh`) are refused unless true. |
| `requireSignedManifests`, `requireTwoPersonForAssertions` | Read by run manifests and the review gate (see "Audit and evidence" and "Two-person review"). |

**Commands.** `understudy policy show` prints the policy in force, where it came from, its key id and hash.
`policy verify` exits 0 when the policy is valid or absent and 2 when it is invalid. `policy check <channel>
<destination>` asks the egress gate without connecting: exit 0 allowed, 1 blocked. `understudy doctor` prints an
"Org policy" line, and an invalid policy makes doctor fail. Identity is self-asserted: it is recorded, and nothing
here checks who runs a test.

## Egress

With an org policy in force, every path that can leave the Mac asks one gate before it connects or spawns. Each
attempt is appended to `<run dir>/egress.jsonl`, and the run result records `egress: {attempted, blocked, allowed}`.
Attempts outside a run go to `.understudy/egress.jsonl`: those are `memory sync` and `review export`. The full list
of paths, with file and line, is in [the egress inventory](../development/egress-inventory.md). Without a policy,
nothing is recorded and nothing changes.

- **In-process HTTP** checks the host against `egressAllow`. That covers OpenAPI tools, OTLP export and requests to
  the local model server.
- **Child processes that can reach the network by themselves** are refused under a lock that does not allow them,
  because no in-process allowlist can fence a child. `codex` and `claude` are allowed when the cap is
  frontier or auto and the provider is approved. The local model server is allowed when the cap is local or above;
  it listens on 127.0.0.1 and sets `HF_HUB_OFFLINE=1`. `git` remotes and `gh` are allowed with `allowRemoteSync`;
  local paths and `file://` always are. MCP servers and script tools are allowed only with
  `process:<name>` in `egressAllow`, for example `process:python3`.
- **Model downloads.** `scripts/setup-models.sh` asks `policy check modelDownload` for pypi.org and huggingface.co
  first. Under a loopback-only lock, install from an internal mirror or an offline bundle instead.

**Proof that does not rely on our own log.** `scripts/zero-egress.sh` runs playbooks with the engine inside a
macOS sandbox (`sandbox-exec`, profile `scripts/zero-egress/profile.sb`). The sandbox allows loopback and local Unix
sockets, and nothing else, not even DNS. The simulator and the app under test run outside it. After each run the
script does five things:
- it checks that the engine and its children were sandboxed;
- it reads what the kernel denied them;
- it samples `lsof` for any socket that is not loopback;
- it plants one outbound connection in the same sandbox, to show that the kernel denies and logs it;
- it writes `sandbox.json` and `egress-attestation.json` (`understudy attest <run dir>`) into the run folder, or into
  `<run dir>/rerendered/` when the run has a manifest, so the manifest keeps verifying.

```sh
scripts/device-lock.sh scripts/zero-egress.sh --policy offline --device <udid> playbooks/wdio/login.feature.md
```

On the development Mac (2026-12-22), these runs passed inside the sandbox: six wdio replays and the shop login
under `offline`, and the wdio login, a free-form login with local models (`--no-memory`) and the shop login under
`local`. The kernel logged 0 denied connections and `lsof` saw no socket that was not loopback, while every
negative control was denied. Limits:
- `sandbox-exec` is deprecated by Apple, though it still works on macOS 27.3.
- XPC requests to system services are not network calls to the sandbox. The engine makes none that fetch data,
  but the sandbox would not catch them.
- The script samples the process tree once a second. A child that starts and exits between two samples is not
  checked for the sandbox or listed by `lsof`. The kernel log still records any connection it was denied, because
  every child inherits the sandbox.
- The engine's own egress attestation is inside the manifest (written before sealing). `sandbox.json` and the
  attestation that includes the sandbox result are measured from outside after the run, so they sit under
  `rerendered/`, and `understudy verify` lists them as not covered by the manifest.
- The model sidecar appears as `Application` (Python's app bundle name) in the process chain.
- Only the managed preferences route holds against the person who uses the Mac. They can unset the environment
  variable or delete the file in Application Support, and the policy is then gone. An organisation that needs the lock to
  hold should deliver it by MDM.

## Roles

Off until you add `.suite/roles.yaml`.

`.suite/roles.yaml` in the project folder:

```yaml
twoPersonForAssertions: true      # optional; the signed org policy can also require it
assignments:
  - identity: alice@example.com
    roles: [reviewer]
  - identity: bob@example.com
    roles: [reviewer, runner]
  - identity: audit@example.com
    roles: [auditor]
```

| Role | May |
|---|---|
| `reviewer` | accept or reject proposals (`proposals accept\|reject`), press Done on the review of explored cases, and run `review export` |
| `runner` | start CI runs (`run --ci`) |
| `auditor` | read-only commands: `report`, and `audit` and `verify` where they exist |
| `author` | write playbooks; no review rights |
| `admin` | everything above, and edit policy files |

A refusal names the missing role, for example: `alice@example.com (recorded, self-asserted) has the role reviewer … but to start CI runs needs the role runner or admin.` An unreadable roles file refuses every role-controlled action until it is fixed. The checks sit in the proposal and candidate stores, so the command line and the MCP tools both follow them.

**Identity is recorded, not authenticated.** It is `UNDERSTUDY_IDENTITY` if set, else `git config user.email`, else the macOS user name. Anyone who can change their git email can claim another identity; without single sign-on (not built) this is a bookkeeping control, not a security boundary. 

### Two-person review

When the roles file says `twoPersonForAssertions: true` (or the org policy requires it), a change to an assertion needs two different reviewers, and the person who caused the change can't be one of them. Assertion means a `Then` step, a typed check (`[id]`) or `assertions:` front matter. The stored text of a proposal's step has no keyword, so the check looks the step up in the playbook (scenario and step number) and uses its effective keyword: an `And` or `But` after a `Then` is an assertion. A step that can't be found in the playbook (moved, renamed, file gone) counts as an assertion change: the check fails closed. A discovery candidate that contains any such line counts, which is nearly every candidate. The first approval is stored on the proposal or candidate and it stays pending; `proposals list` shows "1 of 2 approvals". Approving twice as the same person, or as the author, is refused. Rejecting needs the reviewer role only.

## Checking the models

`config/models.lock.json` pins each default model's repository, revision and the SHA-256 of every file; the installation carries a copy.
`understudy doctor --verify-models` hashes the installed files again, offline, and exits 1 on any difference. It detects change since the lock was
made, not whether the weights are the publisher's. The vision model is converted on your Mac, so its files can differ from the lock of
another Mac; `scripts/model-lock.py` writes a lock for yours.

## Managed Macs

The program needs no privacy profile. [`examples/org-policy`](../../examples/org-policy/org-policy.mobileconfig) is a sample profile that delivers an org policy as
managed preferences. It has not been tried with an MDM server.

## Audit and evidence

What a run leaves behind that a reviewer can check later: a hash-chained audit log and a manifest of the run folder. Both are
**tamper-evident**, not tamper-proof: they let you notice a change, they do not stop one. Nothing here is "certified" or
"conformant" to anything.

**What is on by default.** With no signing key, no policy and no audit folder, a run only gains an unsigned
`manifest.json` in its run folder. The audit log and the signature switch on when any of these holds: `UNDERSTUDY_SIGNING_KEY`
is set, `<project>/.understudy/audit/` exists (`understudy audit init` creates it), or the process configured the log itself
(the org policy loader does).

### Who did it: recorded, not authenticated

Every audit record has an `actor`: `git config user.email` of the project, else the macOS user name. Each record says
`identity: self-asserted`. Without single sign-on anyone with a shell can set that email to anything, so read the actor as "what
the machine said", never as proof of who it was. SAML and SCIM are not built.

### The audit log

`<project>/.understudy/audit/audit.jsonl`, one JSON record per line, append-only. Each record's `hash` is the SHA-256 of its
canonical JSON (sorted keys) with `hash` empty, and `prevHash` is the hash of the record before it. Appends take a `flock`, so two
processes can write at once. What goes in:

| kind | when | detail (never secrets, typed text, tool arguments or error text) |
|---|---|---|
| `run.start`, `run.end` | around each run | playbook, policy, device; status, model calls, memory hits |
| `tool.call` | each tool call of the run (from `tools.jsonl`) | tool name, purpose, policy outcome, ok |
| `guard` | each action-guard match (from `guard.jsonl`) | decision, rule, tool, role of the target |
| `egress` | runs that have an `egress.jsonl` | counts: attempted, blocked, allowed |
| `approval`, `rejection` | `proposals accept/reject`, the review of explored cases | item, playbook, decision |
| `manifest` | after the manifest is written | file, its SHA-256, signed yes/no |
| `policy` | policy events, and a missing key when policy requires signatures | event |

Run records are appended when the run ends, from the files the run wrote, so their timestamps are the original event times and
their position in the chain is the end of the run. Other components add records with the one-line call
`Audit.append(kind:actor:subject:detail:)` (GovernanceKit); it does nothing until the log is switched on.

```
understudy audit init                       # start the log in this project
understudy audit verify                     # exit 1 on any problem
understudy audit export --format jsonl      # or cef (ArcSight CEF:0), --since 2026-12-01
```

`audit verify` finds an **edited** record (its hash no longer matches, or the next record no longer points at it), a **deleted**
record (a gap in the sequence numbers), a **reordered** record, a line that is not a record, and a **cut-off tail**, but the last
one only with an anchor: every run manifest in the project that names an `auditHead` is an anchor, and verification fails if that
head is not in the chain. On its own a chain cannot show that its newest records were removed, and someone who can rewrite the
whole file (and the manifests) can replace the chain with another consistent one. Signed manifests (below), copies of the head
kept elsewhere (a SIEM export, a ticket) and file permissions are what close that gap.

### Run manifests

After each run, `RunSession.execute` writes a manifest into the run folder: the SHA-256 and size of every file in it, the playbook
file's hash and git commit (`+dirty` when it has uncommitted edits), the effective model policy, the models used per lane (name
as the provider reports it; the weight checksum and revision are taken from `config/models.lock.json` when the lock knows the model, so they say what the lock records, not that the installed files were re-hashed for this run; `doctor --verify-models` does that; a model the lock doesn't list has no checksum), the proposals and candidates
approved for that playbook, the audit head after `run.end`, and the egress counts. It never throws and never changes the run's
result.

* **No key:** `manifest.json`, unsigned. It shows what was recorded; it proves nothing against someone who can edit both the
  evidence and the manifest.
* **Key:** `UNDERSTUDY_SIGNING_KEY=/path/to/key` (a raw 32-byte Ed25519 private key; hex or base64 text of the same bytes also
  works) makes the run write `manifest.signed.json` instead: the manifest plus an Ed25519 signature over its canonical JSON. The
  variable carries a path, never the key.

```
understudy audit keygen ~/keys/understudy-signing     # writes the key (0600) and .pub (base64)
UNDERSTUDY_SIGNING_KEY=~/keys/understudy-signing understudy run …
understudy verify .understudy/runs/<run> --public-key understudy-signing.pub --require-signed
```

`understudy verify` lists files **modified**, **missing** and **added** since the run, checks the signature against the public
keys **you** give it (a key stored next to the manifest is never trusted), and checks the manifest's audit head against the
chain. It says "verified" only for a valid signature over matching files. An unsigned manifest, or a signed one without
`--public-key`, is reported as "hashes match, signature not checked", and fails with `--require-signed`. Exit code 1 means
something is wrong or unverified.

Keep the private key off the machines that run tests if the point is to catch someone who controls them. If the key sits on the
same Mac, a signature shows the manifest was not changed after signing, not that the signer was honest.

### Re-rendering a signed run

`understudy report <run>` on a run that has a manifest does **not** touch the signed files: it writes the new reports into
`<run>/rerendered/` (a `steps` link there lets screenshots resolve), and `understudy verify` ignores that folder, so verification
still passes. A run without a manifest is re-rendered in place as before. `verify` lists everything under `rerendered/` as "not covered by the manifest" (it doesn't fail), so nobody mistakes those files for sealed ones. Under an org policy the egress attestation is written before sealing, so the manifest covers it; the sandbox result of `scripts/zero-egress.sh` is measured afterwards and goes to `rerendered/`. Extra formats requested on `run` itself
(`--report allure,otel`) are written into the run folder right after it finishes and the manifest is rebuilt to include them,
keeping its audit anchor; a signed manifest is only rebuilt when the key is available, otherwise that step fails with a message.

### Limits

* Only the top-level run of `RunSession.execute` is sealed. A prerequisite playbook the planner runs gets its own run folder
  (the engine makes one per run) and no manifest of its own; its calls are not in the parent's `tools.jsonl`.
* Tool, guard and egress records are copied from the run's own files when it ends; a crash before that loses them from the chain
  (the run folder still has the files).
* The log is local. Shipping it to a SIEM is `audit export` on a schedule; nothing is sent anywhere by this product.
