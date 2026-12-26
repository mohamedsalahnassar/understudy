# Security

## Report a vulnerability

Please **don't open a public issue**. Use GitHub's private form: [Report a vulnerability](https://github.com/mohamedsalahnassar/understudy/security/advisories/new).

Say what an attacker can do, how to reproduce it, and the version (`understudy --version`). Leave real passwords and other people's data out.

This is a project of volunteers, so there is no guaranteed response time. We aim to answer within a week and to publish a fix before the details. You will be credited unless you'd rather not be.

## Supported versions

Only the newest release gets fixes.

## What counts

- Something leaves the Mac under `--policy offline` or `local`
- A forbidden control is used in spite of the [action guard](../docs/guide/discovery.md#the-action-guard)
- A secret ends up in a log, a report, memory or a model request, beyond the [known cases](../docs/guide/security.md#secrets)
- Another program or a web page can use the model server, the test helper or the review page without their token
- A signed manifest, policy or audit log verifies although it was changed

What the program sends, stores and can do is described in [Security and data handling](../docs/guide/security.md). It has not been independently audited.
