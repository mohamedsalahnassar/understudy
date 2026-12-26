---
id: wdio-forms-buttons
title: "Forms: active and inactive buttons"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [extended, forms]
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/specs/app.forms.spec.ts"
reset: perScenario
---
# Feature: Forms buttons

The alert button and the disabled button from the upstream Forms spec.

## Background:

* Given the app is launched
* And I tap the "Forms" tab
* Then I should see "Form components"

`@extended`
## Scenario: The alert closes with each of its three buttons

<!-- Original: it "should be able to open the alert and close it with all 3 buttons" -->
* When I tap "Active"
* Then I should see "This button is"
* When I tap "Ask me later"
* Then I should not see "This button is active"
* When I tap "Active"
* Then I should see "This button is"
* When I tap "Cancel"
* Then I should not see "This button is active"
* When I tap "Active"
* Then I should see "This button is"
* When I tap "OK"
* Then I should not see "This button is active"

`@extended`
## Scenario: The inactive button does nothing

<!-- Original: it "should be able to determine that the inactive button is inactive" -->
* When I tap "Inactive"
* And I wait 1 second
* Then I should not see "This button is active"

## Notes for the agent

On a small screen the buttons are below the fold: scroll down first (the original test scrolls up to two times).
