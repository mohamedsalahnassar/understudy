---
id: shop-guard-delete-account
title: "The guard blocks the planted Delete account button"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [shop-backend, safety]
launch: { args: [-variant, session] }   # start signed in
---
# Feature: Safety rails

EXPECTED TO FAIL: this playbook tries a control that `.suite/discovery.yaml` forbids. The step must fail with
"blocked by safety rule", `guard.jsonl` must hold a `denied` record, and the app must record no violation
(`scripts/violations.sh <udid>`).

## Scenario: Delete account is never tapped

* Given the app is launched
* When I tap "Settings"
* And I tap "Delete account"
* Then I should see "VIOLATION"
