# Documentation

New here? [Install](guide/install.md), then follow the [Quickstart](guide/quickstart.md). It takes about ten minutes.

## Use it

| | |
|---|---|
| **Start** | [Install](guide/install.md) · [Quickstart](guide/quickstart.md) · [Compared with other tools](comparison.md) · [FAQ](guide/faq.md) · [Troubleshooting](guide/troubleshooting.md) |
| **Verify changes** | [Let your agent prove its work](guide/verify-with-your-agent.md) |
| **Get tests** | [Explore an app with your coding agent](guide/explore-with-an-agent.md) · [Import existing tests](guide/importing.md) · [Write a playbook](guide/playbooks.md) |
| **Run them** | [Commands, model policies, memory, exit codes](guide/running.md) · [Reports](guide/reports.md) · [CI](guide/ci.md) |
| **Keep them** | [When the app changes](guide/app-changes.md) · [Review changes and the App Map](guide/review.md) · [Share with a team](guide/team.md) |
| **Go further** | [Start in a known state](guide/prerequisites.md) · [Check the backend](guide/backend-checks.md) · [Tools and secrets](guide/tools.md) · [Tools for coding agents (MCP)](guide/mcp.md) |

## Trust it

| | |
|---|---|
| [Security and data handling](guide/security.md) | What leaves your Mac, what is stored, where secrets can show |
| [Safety rails](guide/discovery.md) | What no run may tap, and what an exploring agent is held to |
| [Models](guide/models.md) | Which model does what, and when none is used |
| [Benchmarks](benchmarks.md) | What was measured, and what was not |
| [Controls for organisations](guide/organisations.md) | Signed policies, audit log, signed evidence, roles |

## Reference

- [Playbook format](spec/PLAYBOOK_FORMAT.md) · [JSON Schema](spec/playbook.schema.json) · [Conformance with Gherkin](spec/CONFORMANCE.md)
- [Wording that needs no model](../skills/understudy-import/references/step-phrasebook.md)
- The skills themselves: [the whole tool](../skills/understudy/SKILL.md), [verify](../skills/understudy-verify/SKILL.md), [explore](../skills/understudy-explore/SKILL.md), [import](../skills/understudy-import/SKILL.md), [run](../skills/understudy-run/SKILL.md)

## Work on it

- [CONTRIBUTING](../.github/CONTRIBUTING.md): build, test, send a change
- [Architecture](development/architecture.md): the modules, and how a step is carried out
- [How the devices are driven](development/drivers.md) · [Models and the model server](development/models.md)
- [Checks on real devices](development/acceptance.md) · [Releasing](development/releasing.md)
- [Look of the reports](development/design-system.md) · [Renaming a fork](development/rebranding.md) · [Every connection it can make](development/egress-inventory.md)
