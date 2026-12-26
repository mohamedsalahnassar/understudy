---
id: wdio-spec-forms
title: "Forms spec: input, switch and buttons"
app:
  ios: org.wdiodemoapp
platforms: [ios]
tags: [imported, forms]
data:
  typed: "Hello, this is a demo app"
  dropdownArrow: "\U000F0140"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/specs/app.forms.spec.ts"
reset: perScenario
---
# Feature: Form elements

Imported from the mocha spec `app.forms.spec.ts` and refined by hand (see IMPORT_REPORT.md).

## Background:

<!-- Original: await TabBar.waitForTabBarShown() -->
* Given the app is launched
* Then I should see "Home"

<!-- Original: await TabBar.openForms() -->
* When I tap the "Forms" tab

<!-- Original: await FormScreen.waitForIsShown(true) -->
* Then I should see "Form components"

## Scenario: should be able type in the input and validate the text

<!-- Original: await FormScreen.input.setValue(text) -->
* When I enter "${typed}" into the "text-input" field

<!-- Original: await expect(FormScreen.inputTextResult).toHaveText(expect.stringContaining(text)) -->
* Then I should see "${typed}"

## Scenario: should be able turn on and off the switch

<!-- Original: await expect(await FormScreen.isSwitchActive()).toEqual(false) -->
* Then the "switch" should be "0"

<!-- Original: await FormScreen.tapOnSwitch(); await expect(await FormScreen.isSwitchActive()).toEqual(true) -->
* When I tap "switch"
* Then the "switch" should be "1"

<!-- Original: await FormScreen.tapOnSwitch(); await expect(await FormScreen.isSwitchActive()).toEqual(false) -->
* When I tap "switch"
* Then the "switch" should be "0"

## Scenario: should be able select a value from the select element

<!-- Original: await FormScreen.tapOnDropDown(); await Picker.selectValue(valueOne) (row 3; the wheel opens on its placeholder) -->
* When I tap "${dropdownArrow}"
* And I scroll down
* And I scroll down
* And I scroll down
* And I tap "Done"

<!-- Original: await expect(await FormScreen.getDropDownText()).toContain(valueOne) -->
* Then the "text_input" field should contain "This app is awesome"

<!-- Original: await FormScreen.tapOnDropDown(); await Picker.selectValue(valueTwo) (row 1) -->
* When I tap "${dropdownArrow}"
* And I scroll up
* And I scroll up
* And I tap "Done"

<!-- Original: await expect(await FormScreen.getDropDownText()).toContain(valueTwo) -->
* Then the "text_input" field should contain "webdriver.io is awesome"

<!-- Original: await FormScreen.tapOnDropDown(); await Picker.selectValue(valueThree) (row 2) -->
* When I tap "${dropdownArrow}"
* And I scroll down
* And I tap "Done"

<!-- Original: await expect(await FormScreen.getDropDownText()).toContain(valueThree) -->
* Then the "text_input" field should contain "Appium is awesome"

## Scenario: should be able to open the alert and close it with all 3 buttons

<!-- Original: await FormScreen.tapOnActiveButton(); expect(await NativeAlert.text()).toContain("This button is") -->
* When I tap "Active"
* Then I should see "This button is"

<!-- Original: await NativeAlert.topOnButtonWithText("Ask me later"); await NativeAlert.waitForIsShown(false) -->
* When I tap "Ask me later"
* Then I should not see "This button is"

<!-- Original: await FormScreen.tapOnActiveButton(); await NativeAlert.waitForIsShown(true) -->
* When I tap "Active"
* Then I should see "This button is"

<!-- Original: await NativeAlert.topOnButtonWithText("Cancel"); await NativeAlert.waitForIsShown(false) -->
* When I tap "Cancel"
* Then I should not see "This button is"

<!-- Original: await FormScreen.tapOnActiveButton(); await NativeAlert.waitForIsShown(true) -->
* When I tap "Active"
* Then I should see "This button is"

<!-- Original: await NativeAlert.topOnButtonWithText("OK"); await NativeAlert.waitForIsShown(false) -->
* When I tap "OK"
* Then I should not see "This button is"

## Scenario: should be able to determine that the inactive button is inactive

<!-- Original: await NativeAlert.waitForIsShown(false) -->
* Then I should not see "This button is"

<!-- Original: await FormScreen.tapOnInActiveButton(); await driver.pause(1000); await NativeAlert.waitForIsShown(false) -->
* When I tap "Inactive"
* And I wait 1 second
* Then I should not see "This button is"

## Notes for the agent

- The dropdown opens a picker wheel. With a wheel on screen, "scroll down" selects its next row and "scroll up" the one before. Rows: "Select an item...", "webdriver.io is awesome", "Appium is awesome", "This app is awesome". It opens on the row selected before.
- On a small screen the buttons are below the fold: scroll down first.
- The switch reports `0` or `1` as its value on iOS.
- The text typed into the field is echoed under "You have typed:". That echo exposes no identifier on iOS.
