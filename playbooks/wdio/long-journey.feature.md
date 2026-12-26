---
id: wdio-long-journey
title: "Long journey: sign up, log in, forms, swipe"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios]            # the dropdown is a picker wheel on iOS and a dialog on Android
tags: [extended, journey]
# Written by hand from the flows this upstream suite covers; not an import of one test.
source: "https://github.com/webdriverio/appium-boilerplate/tree/993f1af009aba86f31beb26296b7bc40074eddbc/tests"
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app, hard-coded in its upstream tests.
  # For a real app write `password: secret:<name>` and never commit the value.
  password: "Test1234!"
  tooShortPassword: "Test12"
  typed: "Hello, this is a demo app"
  # The arrow of the dropdown is an icon-font character. It is the only part of the dropdown that reacts to a tap on iOS.
  dropdownArrow: "\U000F0140"
---
# Feature: Long journey

Hand-written: one long scenario across the demo app, without a restart.

`@extended`
## Scenario: Sign up, log in, fill in the form and browse the cards

* Given the app is launched
* And I tap the "Login" tab
* Then I should see "Login / Sign up Form"

<!-- Sign up -->
* When I tap "Sign up"
* And I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I enter "${password}" into the "input-repeat-password" field
* And I tap "SIGN UP"
* Then I should see "You successfully signed up!"
* When I tap "OK"
* Then I should not see "You successfully signed up!"

<!-- Log in, first with a password that is too short -->
* When I tap the "Login" button
* Then I should not see "Confirm password"
* And the "input-email" field should be "${email}"
* When I enter "${tooShortPassword}" into the "input-password" field
* And I tap "LOGIN"
* Then I should see "Please enter at least 8 characters"
* And I should not see "You are logged in!"
* When I enter "${password}" into the "input-password" field
* And I tap "LOGIN"
* Then I should see "You are logged in!"
* When I tap "OK"
* Then I should not see "You are logged in!"

<!-- Forms: text, switch, dropdown, alert -->
* When I tap the "Forms" tab
* Then I should see "Form components"
* When I enter "${typed}" into the "text-input" field
* Then I should see "${typed}"
* When I tap "switch"
* Then I should see "Click to turn the switch OFF"
* When I tap "${dropdownArrow}"
* And I scroll down
* And I scroll down
* And I tap "Done"
* Then the "text_input" field should be "Appium is awesome"
* When I tap "Active"
* Then I should see "This button is active"
* When I tap "Cancel"
* Then I should not see "This button is active"

<!-- Swipe: the cards move sideways, the hidden text is further down -->
* When I tap the "Swipe" tab
* Then I should see "FULLY OPEN SOURCE"
* When I swipe left
* Then I should see "JS.FOUNDATION"
* And I should not see "FULLY OPEN SOURCE"
* When I scroll down
* And I scroll down
* Then I should see "You found me!!!"
* And I should not see "Swipe horizontal"

<!-- The form kept its state while other tabs were open -->
* When I tap the "Forms" tab
* Then the "text_input" field should be "Appium is awesome"
* And I should see "Click to turn the switch OFF"
* When I tap the "Home" tab
* Then I should see "Demo app for the appium-boilerplate"

## Notes for the agent

- The scenario never restarts the app, so each part starts on the screen the previous one left.
- `Sign up` and `Login` above the fields choose the form; `SIGN UP` and `LOGIN` are the submit buttons.
- The dropdown opens a picker wheel. With a wheel on screen, "scroll down" selects its next row: the first scroll selects "webdriver.io is awesome", the second "Appium is awesome".
- "You found me!!!" is two pages down on the Swipe screen.
