# Understudy and the other ways to test an app's screens

What is different, when to choose which, and how they go together. We wrote this about our own tool, so check what matters to you; the
[sources](#sources) are at the end, and [corrections](https://github.com/mohamedsalahnassar/understudy/issues) are welcome. State: December 2026.

## In short

| | Understudy | XCUITest | Espresso, Compose tests | Appium + WebdriverIO + Cucumber | Maestro | Detox | Journeys (Android Studio) |
|---|---|---|---|---|---|---|---|
| A test is | a Markdown page in plain language | Swift code | Kotlin or Java code | Gherkin, plus code for each sentence | YAML | JavaScript | XML with plain-language steps |
| Platforms | iOS, Android | iOS | Android | iOS, Android, more | iOS, Android, web | iOS, Android (React Native) | Android |
| Who finds the button | the program, by what a person sees; then remembers it | your query | your matcher | your selector | text or id you write | your matcher | an AI agent |
| AI model in a repeated run | none, as a rule | none | none | none | none, as a rule | none | an agent carries it out |
| Knows which tests a code change touches | **yes** (`affected`) | no | no | no | not that we found | no | not that we found |
| Tests the test | **yes** (`prove`) | no | no | no | not that we found | no | not that we found |
| Instructions for coding agents | five skills and an MCP server | general tools | general tools | general tools | an MCP server | general tools | inside the IDE and its command line |
| Fakes the server | built in | in your code | in your code | in your code | through scripts or your own server | in your code | not that we found |
| Looks inside the app | database, files, settings (read only) | through what you build in | **yes, everything**: runs in the app's process | little | no | some, waits for the app's work | no |
| At the same time | several simulators on a Mac, several Macs | several simulators, built into Xcode | several devices | several devices, large farms | several devices, its cloud | several devices | see its page |
| Real phones | **not yet** | yes | yes | yes | Android; for iOS see its documentation | Android | the device you select |
| Runs on | a Mac with Apple silicon | a Mac | Mac, Windows, Linux | Mac, Windows, Linux | Mac, Windows, Linux | Mac; Linux for Android | where Android Studio runs |
| Age | a beta from December 2026 | many years | many years | many years | years | years | new |

## Against the platforms' own tests: XCUITest and Espresso

They are the closest to the platform, get new features first, and run on real devices. Espresso even runs inside the app, so it knows when the app is
idle and can replace any part of it. If your team writes and looks after such tests, keep them.

| | XCUITest, Espresso | Understudy |
|---|---|---|
| **To write one** | a developer writes code, builds a test target and waits for the compiler | a person or an agent writes sentences; nothing is compiled |
| **iOS and Android** | two tests, in two languages | one file, if both apps use the same words |
| **When a button is renamed** | the test breaks until somebody changes the code | often found again; the step then waits for a person's yes. A *check* on the old name still fails |
| **When a coding agent works on the app** | it can write such tests, and it can also quietly change what they expect | the skill makes it name every changed check, and `affected` prints them from git |
| **Speed** | no server or helper in between; Espresso is the fastest of all | the login of the demo app takes 11 s on iOS and 7 s on Android, start included. We haven't measured the same test in code |
| **Reach** | everything code can do | the steps of the [phrasebook](../skills/understudy-import/references/step-phrasebook.md), stubs, a look into the app's data, and your own scripts and API |

The same check in the three of them:

```swift
// XCUITest
let app = XCUIApplication(); app.launch()
app.textFields["Email"].tap(); app.textFields["Email"].typeText("sam@example.com")
app.secureTextFields["Password"].tap(); app.secureTextFields["Password"].typeText(password)
app.buttons["Log in"].tap()
XCTAssertTrue(app.staticTexts["Welcome back"].waitForExistence(timeout: 5))
```

```kotlin
// Espresso
onView(withId(R.id.email)).perform(typeText("sam@example.com"))
onView(withId(R.id.password)).perform(typeText(password), closeSoftKeyboard())
onView(withText("Log in")).perform(click())
onView(withText("Welcome back")).check(matches(isDisplayed()))
```

```markdown
<!-- Understudy: iOS and Android -->
* Given the app is launched
* When I enter "sam@example.com" into the "Email" field
* And I enter "${password}" into the "Password" field
* And I tap "Log in"
* Then I should see "Welcome back"
```

## Against Cucumber with WebdriverIO and Appium

This is the closest in looks: Gherkin sentences, both platforms. The difference is what stands behind a sentence.

```mermaid
flowchart LR
  subgraph usual [Cucumber + WebdriverIO + Appium]
    A[Sentence] --> B[Step definition<br/>code you write] --> C[Page object<br/>code you write] --> D[Selector for iOS<br/>selector for Android] --> E[Appium server] --> F[Driver] --> G[App]
  end
  subgraph here [Understudy]
    H[Sentence] --> I[understudy] --> J[App]
  end
```

- **Nothing between the sentence and the app is yours to maintain.** No step definitions, page objects or selectors, no Node project, no Appium server and drivers to keep at versions that fit.
- **You give up freedom for that.** A step definition can do anything. Here you have a fixed set of steps, and tools of your own for the rest.
- **You also give up the ecosystem**: device farms, other languages, web and desktop, and years of answers on the internet.
- **You can move over, or try.** `understudy import` reads features with their step definitions, WebdriverIO specs, Maestro flows and XCUITest classes, and drafts playbooks from them. The old
  suite stays where it is. [How](guide/importing.md)

## Against Maestro

Maestro has the same wish: short tests without code. It is older, has a cloud and a visual editor, and its flows know loops, conditions and JavaScript. Choose it for a proven tool of
that kind. Understudy adds what we found missing there: the steps are sentences a product owner can read, a test must prove that it can fail, a code change is matched to its tests, and a renamed button waits for a yes
instead of breaking the flow.

## Against an AI agent that tests every time

Tell an agent "test the login" and it looks at each screen, thinks, and taps. That works, and it costs tokens and time in every run, may go another way tomorrow, and it judges its own work.
Android Studio's Journeys are a well-integrated form of this. Understudy uses your agent where thinking is needed, to find and write tests, and plain code where repetition is: 6 model calls for a login in free wording the first time, 0
after that ([measured](benchmarks.md#a-login-first-time-and-from-memory)).

## Which one?

| Your case | Take |
|---|---|
| A coding agent changes your app, and you want proof on a simulator | Understudy |
| Few or no UI tests, iOS and Android | Understudy, or Maestro |
| Product people or testers should read and write the tests | Understudy, or Cucumber if you have the code behind it |
| Release sign-off on real phones, many models | XCUITest and Espresso, or Appium with a device farm |
| Logic, calculations, single views | Unit tests, Compose tests, snapshot tests. Always first |
| A game, or screens drawn by yourself | None of these reads it well |
| A coded suite that works | Keep it. Run Understudy beside it for what the agents change |

## Sources

[Xcode UI automation, WWDC25](https://developer.apple.com/videos/play/wwdc2025/344/) ·
[Espresso](https://developer.android.com/training/testing/espresso) ·
[Appium, parallel tests](https://appium.github.io/appium.io/docs/en/advanced-concepts/parallel-tests) ·
[WebdriverIO's mock is for browsers](https://webdriver.io/docs/api/browser/mock) ·
[Maestro documentation](https://docs.maestro.dev/), [its MCP server](https://docs.maestro.dev/getting-started/maestro-mcp), [several devices](https://docs.maestro.dev/maestro-flows/flow-control-and-logic/specify-and-start-devices) ·
[Detox](https://github.com/wix/Detox) ·
[Journeys for Android Studio](https://developer.android.com/studio/gemini/journeys)
