# Set-up, once per project

The tools come from the `understudy` program on this Mac. The user runs this in the project folder, in a terminal:

```bash
understudy setup --app /path/to/your.app
```

`--app` is the build to test: a simulator `.app` or an `.apk`. On iOS it is what makes a clean start clean.

It checks Xcode and the devices, prepares the test helper, puts these skills into the project and adds the tools to
Claude Code (`.mcp.json`) and Codex (`.codex/config.toml`). It asks whether the agent may look at the app's screens;
what is on them then goes to the agent's model. **That answer is the user's.** Never run `setup --explore` for them
without being told to.

Then the agent has to be started again, so that it sees the tools. A booted simulator or emulator is needed for a run.

Optional, and worth it: `understudy discover init` asks for the journeys that matter, a test account and what must never
be tapped. The answers are kept in `.suite/discovery.yaml`.

If `understudy` is not found, it is not installed: see the installation page of the documentation.

An agent with a terminal could go around these tools. Where that matters, allow it only the tools of this server.
