# What the suite importers follow

`import wdio`, `import maestro` and `import xcuitest` read the source without running it. What they cannot work out
becomes a `# TODO(import): …` with the reason; they never guess a step. All of them mask text typed into password
fields and turn it into a `secret:` reference.

| Status in the report | Meaning | What you do |
|---|---|---|
| converted | steps in phrasebook form | check the names against the app |
| partial | steps, plus a TODO for what they leave out | decide if the missing part matters; add it or report it |
| runtime | the runtime does this itself (waits, keyboard) | nothing |
| unsupported | a TODO only | write the steps by hand, or report the gap |

## WebdriverIO / Appium specs

Followed: `describe`, `it`, `before`/`beforeEach`, imports, page objects (classes, getters, methods, arguments),
`driver.isIOS` branches for the chosen platform, `setValue`, `click`, `waitForDisplayed`, `expect(...)` on visibility
and text. Selectors: `~id`, and XPath, predicate or UiSelector expressions that only compare a text.

Not followed: `if` on what is on screen, loops over elements, `driver.execute`, web contexts, gestures by coordinates,
structural XPath and class chains. `afterEach` is reported but not imported.

`--app-source` turns `~button-LOGIN` into the visible `LOGIN`, when the React Native source says so. Without it, ids
stay as they are, and on iOS the id of a button often does not reach the accessibility tree.

## Maestro flows

Followed: `launchApp`, `tapOn`, `inputText`, `eraseText`, `assertVisible`, `assertNotVisible`,
`extendedWaitUntil`, `scroll`, `scrollUntilVisible`, `swipe` by direction, `back`; `runFlow` with its
`env` (inlined, so a shared flow is counted once for each flow that uses it); `when: platform`; `retry`; `repeat` with
a small fixed count. Flows that others use through `runFlow` get no draft of their own.

Maestro selectors are regular expressions for the whole text. `.*Save.*` becomes `"Save"`; patterns with
alternatives, classes or quantifiers become TODOs. `inputText` types into the field tapped before it: a TODO appears
when that field is not known.

Not followed: `evalScript`, `runScript`, `when: visible`, `when: true: ${…}` on script output, `optional: true`,
`index`, `childOf` and other relative selectors, taps at a point, `pressKey: Enter`, and every other
command (`doubleTapOn`, `longPressOn`, `openLink`, `copyTextFrom`, …).

## XCUITest classes

Followed: `test…` methods, `setUp`, helper methods, base classes, robots and page objects, extensions, enums with
raw values, `app.buttons["x"]` and the other typed queries, `tap`, `typeText`, `swipeUp`, `waitForExistence`,
`XCTAssert…` on existence and labels, `XCTWaiter` with existence predicates, `guard … else { XCTFail }`.

Not followed: launch arguments and environment (the app starts without them: **find out what they change before you
trust the draft**), `element(boundBy:)`, counts, `isSelected`, `isEnabled`, frames, `press(forDuration:)`, rotation,
picker wheels, activities in other apps, screenshots and visual checks. `tearDown` is reported but not imported.

## The same in all formats

- A long wait (`timeout: 60000`) is partial: a check waits a few seconds only. Split the step or wait for something
  that appears earlier.
- "Not visible" on an id is partial for wdio: the check also passes when the id never reaches the device. Use the
  visible text.
- Typing twice into one field appends in the source and replaces in a playbook: join the texts.
