---
id: wdio-forms
title: "Forms: text input and switch"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [smoke, forms]
data:
  typed: "Hello, this is a demo app"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/specs/app.forms.spec.ts"
reset: perScenario
---
# Feature: Forms

Text input and switch, from the upstream mocha spec.

## Background:

<!-- Original: beforeEach: waitForTabBarShown, openForms, FormScreen.waitForIsShown -->
* Given the app is launched
* And I tap the "Forms" tab
* Then I should see "Form components"

`@smoke`
## Scenario: Type in the input and validate the text

<!-- Original: it "should be able type in the input and validate the text" -->
* When I enter "${typed}" into the "text-input" field
* Then I should see "${typed}"

`@smoke`
## Scenario: Turn the switch on and off

<!-- Original: it "should be able turn on and off the switch" (the switch state is read from the text below it) -->
* Then I should see "Click to turn the switch ON"
* When I tap "switch"
* Then I should see "Click to turn the switch OFF"
* When I tap "switch"
* Then I should see "Click to turn the switch ON"

## Notes for the agent

- The input accepts at most 30 characters.
- The line under the switch reads "Click to turn the switch ON" while it is off, and "... OFF" while it is on.
- The text typed into the field is echoed under "You have typed:". That echo exposes no identifier on iOS.
- The app restarts before each scenario (`reset: perScenario`), so the keyboard is closed and the switch is off.
