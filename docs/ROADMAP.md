# Roadmap

What we would like to do next, in rough order. Nothing here has a date. If something matters to you, say so in its issue or in
[Discussions](https://github.com/mohamedsalahnassar/understudy/discussions), or build it.

## Before 1.0

### 1. A result you can believe

- **A crashed app never passes**: on [iOS](https://github.com/mohamedsalahnassar/understudy/issues/15), on [Android](https://github.com/mohamedsalahnassar/understudy/issues/16), and [the crash report](https://github.com/mohamedsalahnassar/understudy/issues/17) is kept.
- **`prove` tests [every check](https://github.com/mohamedsalahnassar/understudy/issues/18)**, not only the last one.
- **`affected` says [what to run when nothing matches](https://github.com/mohamedsalahnassar/understudy/issues/19).**
- **[Planted bugs](https://github.com/mohamedsalahnassar/understudy/issues/22)**: how many of them are caught, measured before each release.
- **[Android on a device in CI](https://github.com/mohamedsalahnassar/understudy/issues/21)**, every week like iOS.

### 2. Easy to try, easy to share

- **[Ten apps we have never seen](https://github.com/mohamedsalahnassar/understudy/issues/23).** Everything so far was measured on one Mac. Reports from yours decide what comes first.
- **A [comment on the pull request](https://github.com/mohamedsalahnassar/understudy/issues/24)** with the results, building on a [tested Actions example](https://github.com/mohamedsalahnassar/understudy/issues/10).
- **[Proofs shared](https://github.com/mohamedsalahnassar/understudy/issues/25)** with the team and CI.
- **[Installing in one line](https://github.com/mohamedsalahnassar/understudy/issues/26)**, without a version number.

### 3. More from each test

- [Affected tests found by the code they run](https://github.com/mohamedsalahnassar/understudy/issues/27)
- [One playbook under several conditions](https://github.com/mohamedsalahnassar/understudy/issues/28): dark mode, large text, landscape, other languages
- [An accessibility audit](https://github.com/mohamedsalahnassar/understudy/issues/29) of every screen a test visits
- [Video of a failure](https://github.com/mohamedsalahnassar/understudy/issues/30), and [which tests are flaky](https://github.com/mohamedsalahnassar/understudy/issues/31)
- [More steps](https://github.com/mohamedsalahnassar/understudy/issues/32): push, location, Face ID, pickers, counts
- **Better exploring on iOS.** It is behind Android ([numbers](benchmarks.md#exploring-apps-it-had-never-seen)); a new round on apps it hasn't seen is due.

### 4. More places

- **Physical phones.** [Android](https://github.com/mohamedsalahnassar/understudy/issues/9) first; the driver is there but untried. Then [iPhone](https://github.com/mohamedsalahnassar/understudy/issues/33), which needs its test helper signed with your Apple account.
- [Android tests on Linux](https://github.com/mohamedsalahnassar/understudy/issues/34)
- **[A stable playbook format](https://github.com/mohamedsalahnassar/understudy/issues/35)** and stable command options, with a deprecation path.

## Later

- Your own choice of models and providers
- Importers for Espresso and Detox
- [Button names in languages other than English](https://github.com/mohamedsalahnassar/understudy/issues/11) for pop-ups
- A signed and notarised download

## Not planned

- A hosted service, accounts or telemetry
- Fixing a failing check by itself
- Paid features
