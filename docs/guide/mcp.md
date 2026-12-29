# Coding agents (MCP server)

`understudy mcp` lets a coding agent such as Claude Code, Codex or Cursor check, run and import playbooks. It speaks the
[Model Context Protocol](https://modelcontextprotocol.io) over standard input and output. The agent's program starts it;
you don't run it by hand.

Runs take the same path as `understudy run`: same memory and reports.

## Add the server

`understudy setup` in your project's folder does it for Claude Code (`.mcp.json`) and Codex (`.codex/config.toml`), together with the
skills that tell the agent how to use the tools: see [Install](install.md#set-up-your-project). `.mcp.json` can go into git: everybody
who has Understudy installed can use it. Your answer about exploring is in that file too, so it then holds for them as well.

For another program, add a stdio server by hand. Use the **full path** of the command, because such programs may not see your shell's
`PATH`. For Cursor, in `.cursor/mcp.json` of the project:

```json
{
  "mcpServers": {
    "understudy": {
      "command": "/Users/you/.local/bin/understudy",
      "args": ["mcp", "--project", "/path/to/your/project"]
    }
  }
}
```

`--project` is the folder with your playbooks. The default is the folder the server is started in. Give the program a time limit of
several minutes for each tool if it has one: many runs take longer than one.

Claude Code and Codex have been tried. Cursor has not.

## Use it

> "Run the login playbook on the simulator and tell me why it fails."

| Tool | Does |
|---|---|
| `list_playbooks` | Playbooks of the project, with scenarios and whether each is valid |
| `validate_playbook` | Checks one playbook without a device |
| `run_playbook` | Runs one playbook and waits for the verdict. Takes `path`, and optionally `platform`, `device`, `policy`, `scenario` |
| `affected_playbooks` | What a code change may touch, and what to run when that is unknown: [affected](verify-with-your-agent.md#affected-finds-more-if-you-tell-it-more) |
| `prove_playbook` | Whether a test passes repeatedly and can fail: [prove](running.md#prove) |
| `get_run`, `list_runs` | Results of earlier runs |
| `import_tests` | [Draft playbooks](importing.md) from Cucumber, WebdriverIO, Maestro or XCUITest tests. Never replaces a file. |
| `doctor` | What is missing on this Mac |

`run_playbook` returns the status, every step, and the paths of the reports; for a failed step also the path of its
screenshot. The status is `passed`, `failed` (the app did not do what the playbook expects) or `error` (the run could not
be judged). While it runs, clients that ask for progress get one message per step.

One server does one run at a time; a second request is refused until the first has ended. Two servers, or a server and
a terminal, can still get in each other's way on the same simulator.

Cancelling the request, or closing the agent, stops the run after its current operation.

Started with `--explore`, it also offers `open_app`, `do_steps`, `look`, `save_case`, `review_cases` and `write_playbook`, with which the
agent explores the app itself: see [Explore an app with your own agent](explore-with-an-agent.md).

## What the agent may do

| | |
|---|---|
| **Models** | `offline` and `local` (the default). The policies that can send screenshots to OpenAI or Anthropic are refused unless you start the server with `--allow-frontier`. |
| **Files** | Only inside the project folder, also when a link points outside it |
| **Secrets** | Never returned. Playbooks refer to them as [`secret:<name>`](security.md#secrets); results show `••••`. There is no tool argument for test data, so the agent is not tempted to pass a password. |
| **Sensitive screens** | The server has no option to show them to models |

Two things to know:

- **Results go to your agent's model provider.** That includes step texts, messages with text from the app's screen, and
  any screenshot the agent opens from the run folder. The `offline` and `local` policies only limit what *this tool* sends.
- A run drives the simulator visibly and may reset the data of the app under test.

To hand a secret to a run, use the macOS Keychain, or put `UNDERSTUDY_SECRET_<NAME>` into the server's `env` setting. Some
programs don't pass your shell's variables on.

## Protocol details

The server supports protocol `2026-07-28`, and the handshake of `2025-11-25`, `2025-06-18` and `2024-11-05`. It offers tools
only. `scripts/mcp-smoke.py` in the repository is a small client for trying it.
