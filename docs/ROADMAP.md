# Roadmap

What we would like to do next, in rough order. Nothing here has a date. If something matters to you, say so in its issue or in
[Discussions](https://github.com/mohamedsalahnassar/understudy/discussions), or build it.

## The question we work on

**Does a test written by a coding agent really notice when the app is broken?**

Other tools let an agent drive an app and save what it did. Few ask whether the saved test is worth anything. That is where Understudy can help most, so the work below comes first.

### 1. Tests you can believe

- **Tests that an agent wrote, against [planted bugs](benchmarks.md#bugs-put-in-on-purpose)** it doesn't know: how many do they catch? Ours catch those they look at; that is the easy half.
- **No false passes.** If a test passed and the app was broken, [tell us](https://github.com/mohamedsalahnassar/understudy/issues/new/choose). It goes before everything else on this page.
- **[Android on a device in CI](https://github.com/mohamedsalahnassar/understudy/issues/21)**, every week like iOS.

### 2. Tried by others

- **[Ten apps we have never seen](https://github.com/mohamedsalahnassar/understudy/issues/23)**, by people who already work with a coding agent. Everything so far was measured on one Mac. What stops them comes next.
- **[Installing in one line](https://github.com/mohamedsalahnassar/understudy/issues/26)**, without a version number.

### 3. One file for the agent and the test

- A playbook can already hold notes for the agent. Make it a guide to that part of the app as well: what it is for, how to get there, what to expect and what goes wrong easily.

## Paused

Good ideas, but not before the question above has an answer. If one of them matters to you, say so in its issue; that is what would bring it back.

- **Sharing:** a [comment on the pull request](https://github.com/mohamedsalahnassar/understudy/issues/24), a [tested Actions example](https://github.com/mohamedsalahnassar/understudy/issues/10), [proofs shared](https://github.com/mohamedsalahnassar/understudy/issues/25) with the team
- **More from each test:** [affected tests found by the code they run](https://github.com/mohamedsalahnassar/understudy/issues/27), [several conditions](https://github.com/mohamedsalahnassar/understudy/issues/28), [an accessibility audit](https://github.com/mohamedsalahnassar/understudy/issues/29), [video of a failure](https://github.com/mohamedsalahnassar/understudy/issues/30), [flaky tests](https://github.com/mohamedsalahnassar/understudy/issues/31), [more steps](https://github.com/mohamedsalahnassar/understudy/issues/32), better exploring on iOS ([numbers](benchmarks.md#exploring-apps-it-had-never-seen))
- **More places:** [physical Android phones](https://github.com/mohamedsalahnassar/understudy/issues/9), [iPhones](https://github.com/mohamedsalahnassar/understudy/issues/33), [Linux](https://github.com/mohamedsalahnassar/understudy/issues/34)
- **A [stable playbook format](https://github.com/mohamedsalahnassar/understudy/issues/35)** and stable command options
- **For organisations:** what is there keeps working and gets fixes. Policies, signed evidence and the ISO-style reports get nothing new.
- Your own choice of models, importers for Espresso and Detox, [button names in more languages](https://github.com/mohamedsalahnassar/understudy/issues/11), a signed and notarised download

## Not planned

- A hosted service, accounts or telemetry
- Fixing a failing check by itself
- Paid features
