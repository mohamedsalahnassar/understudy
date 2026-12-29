# Step phrasebook v0.1

The step phrasings the runtime resolves **without a model** (the `L0h` heuristic lane). This file is the contract
between the playbook authors (people, the importer skill) and `HeuristicDecider` in ModelKit. A step that does not
match still runs, but it needs a model lane (`--policy local`, `frontier` or `auto`), and `--policy offline` fails it.

Write one user intent per step. Replace abstract steps (`I enter valid login credentials`) with concrete ones.

## Matching rules

- A leading `I ` is expected for actions. Matching of the fixed words is case-insensitive; a trailing `.` is ignored.
- `"…"` quotes a literal target or value. Use straight double quotes. A literal cannot itself contain `"`.
- `the`, and the optional words shown in `[brackets]`, may be left out. `a|b` means either word.
- Targets (`"X"`, `"F"`) are matched against the element's accessibility identifier first, then its label, then
  value (not for input fields); exact (case-sensitive) match first, then case-insensitive, then loose (`email` matches
  `input-email`). A target may be a plain text element: many React Native buttons expose only their text.
- A kind word is binding: `the "X" button` never taps a tab, a link or an input field. A plain text counts as a button,
  link or option when no real one is called X and only one such text is on screen.
- What an input field holds is never used as its name. Only identifier, label and placeholder are.
- A card or row that is read as one long name (`Vacation, 25 Mar 2027 at 2:08 PM, 90, days left`) can be tapped, long
  pressed or swiped by its title alone, the part before the first comma (`Vacation`), when one control on screen has it.
- When a label is ambiguous (a tab and a button both called `Login`), use `I tap the "X" tab`, the identifier if the
  platform exposes it, or the exact case (`LOGIN`).
- `${name}` is replaced from front-matter `data` (or `--data name=value`) before the step is parsed.
  `secret:` values are resolved at run time and masked in results.

## Actions

| # | Canonical form | Also accepted | Meaning |
|---|---|---|---|
| P1 | `the app is launched` | `I launch the app`, `I open the app` | launch the app under test |
| P2 | `I tap "X"` | `I press\|click [on] [the] "X" [button\|link\|switch\|field\|option]`, `I tap on "X"`, `I tap the "X" button` | tap the element |
| P2a | `I tap "X" next to "Y"` | `I tap the "X" button next to "Y"` (any of P2's kind words) | tap the X that stands by Y, when several are called X |
| P3 | `I tap the "X" tab` | `I tap on the X tab`, `I open the "X" tab` | tap the tab bar item labelled X |
| P4 | `I enter "v" into the "F" field` | `I type "v" into\|in [the] "F" [field\|input]` | focus F, set its text to v |
| P4a | `I enter "v" into the "F" field next to "Y"` | same as P4, then `next to "Y"` | the F that stands by Y, when several fields are called F |
| P5 | `I fill "F" with "v"` | `I fill [in] [the] "F" [field] with "v"` | same as P4 |
| P6 | `I clear the "F" field` | `I clear "F"` | empty the field |
| P7 | `I scroll down` / `I scroll up` | | scroll the screen |
| P8 | `I swipe left` / `I swipe right` | `I swipe up`, `I swipe down` | swipe gesture |
| P8a | `I long press "X"` | `I long press on "X"`, `I press and hold "X"`, with P2's kind words, `next to` or `tab` | press X for about a second |
| P8b | `I swipe left on "X"` / `I swipe right on "X"` | same after `on` | swipe across the row X stands in |
| P9 | `I wait 2 seconds` | `I wait 1 second`, `I wait 0.5 seconds` | fixed pause (avoid; the runtime already waits for the screen to settle) |
| P10 | `I go back` | | platform back |

P8b shows the buttons a row hides; tap the one you want in the next step (`I tap "Delete"`). On iOS the swipe stops half way, so
it sets nothing off by itself. On Android it goes all the way, and in many apps that alone removes the row. Neither P8a nor
P8b is replayed from memory, healed or given to a model.

`next to`: Y is a text or control found exactly once by its whole name, or else a field found exactly once by the text in it. The control meant is the one called X in Y's row
(its vertical middle inside Y's height, or Y's inside its own); with none in the row, the one in the container Y sits in
directly, when that holds one X and no other named thing shares its row. Exactly one, else the step fails: never the
nearest of several. These steps are read from the screen on every run; they are not replayed from memory, healed or
given to a model, so a Y that is gone means not found.

## Again, until, and only if

They go around one action from the table above.

| # | Canonical form | Also accepted | Meaning |
|---|---|---|---|
| C1 | `<action> 3 times` | `<action> twice`; up to 100 | do it that often; the step fails at the first time that doesn't work |
| C2 | `<action> until I see "X"` | `… until I do not see "X"`, `…, at most N times` (else 20) | look first; act and look again. Fails at the limit, or when the action no longer changes the screen |
| C3 | `if I see "X", <action>` | `if I do not see "X", …` | act only if it holds now. Otherwise the step passes, and says that nothing was done |

C3 is for what really comes and goes, such as a permission prompt or a tip. A step that may do nothing proves nothing: put a check after it.

## Assertions

Always written as `Then` / `And` steps. **Assertions are never healed**: if the expected thing is not there, the step fails.

| # | Canonical form | Also accepted | Passes when |
|---|---|---|---|
| A1 | `I should see "X"` | `I see "X"` | some element's text contains X. An identifier counts only in full, and only if it reads like one (`cart-total`) or the element shows no text. Text held by an input field does not count (the test may have typed it): use A3 |
| A2 | `I should not see "X"` | `I do not see "X"` | no element's text, value or identifier contains X, input fields included |
| A3 | `the "F" field should contain "v"` | `the "F" field should show "v"`, `the "F" should contain\|show "v"` | element F's content contains v. For an input field only its value counts, never its placeholder. `""` means the field must be empty |
| A4 | `I should be on the X screen` | `I should be on the "X" screen` | an element identified or labelled `X` or `X-screen` is present |
| A5 | `the "F" field should be "v"` | `the "F" should be\|equal [exactly] "v"` | element F's content is exactly v, upper and lower case included |

"Contains" works on whole words and whole numbers, ignoring case: `Success` is not in `Unsuccessful`, and `50` is not in `1.50`.
Nor is a text in its opposite: `Paid` is not in `Not paid`, and `logged in` is not in `You are not logged in`. Up to three words after a "not", in English and a few other languages; so
write the whole text where it matters. `I should not see "Paid"` stays strict: it fails on `Not paid` too.

For the state of a switch, toggle or checkbox, assert the text the app shows next to it (A3), or its value
(`the "switch" should contain "1"`; iOS reports `0`/`1`).

## Not supported by the heuristic lane

Several steps in one loop or condition, conditions other than "see" (`if the keyboard is shown`), counts, ordering (`the second item`), comparisons, colours and
other visual properties, choosing a picker value by name and drag-and-drop. Either write them in plain English and run with a model
lane, or list them as gaps in the import report.
