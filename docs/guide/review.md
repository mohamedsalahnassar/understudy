# Reviewing changes: Proposals and the App Map

[When the app changes](app-changes.md) explains how runs classify a change. This page is about what you do next, and
about the map of your app that runs build on the way.

## Proposals

A run that gets through a changed screen does not silently adopt the new way. It files a proposal. Nothing is applied
until a person accepts it.

Each proposal shows its kind, the step it belongs to, what memory knew, what the run did instead, a suggested playbook
edit where there is one, and the screenshots.

- **Accept** replaces the remembered decision with the new one. Your playbook file is not edited: if the proposal
  suggests new wording, change the step yourself. A `Then` check is never changed by accepting.
- **Reject** forgets the new way. The engine will not act that way again while the rejection is on file.

On the command line:

```sh
understudy proposals list --state pending
understudy proposals accept <id>
understudy proposals reject <id>
```

Add `--project <dir>` if you are not in the project folder, and `--json` for machine-readable output. Coding agents
connected through MCP can read proposals with `list_proposals`, but cannot accept or reject them.

Proposals are one file each in `.understudy/proposals/`.

## The App Map

Every run records the screens it saw and the moves between them.

```sh
understudy map show
understudy map route WEBDRIVER "Drag and Drop"
```

`map route` prints the shortest known way, by number of moves, between two screens given by name or id.

A screen is recognised by its structure: the fields and screen identifiers it has, otherwise its tab or heading. Typed
values, numbers, times, list contents and loading placeholders don't count. So two screens with the same fields, or the
same heading and nothing else to tell them apart, count as one. The map is a record of what runs have seen, not a
complete description of the app, and runs do not use it to navigate yet.

The map is in `.understudy/appmap/<app id>-<platform>.json`, with one screenshot per screen next to it. Screenshots can
show test data, so treat the folder like your run reports. Delete it to start over.
