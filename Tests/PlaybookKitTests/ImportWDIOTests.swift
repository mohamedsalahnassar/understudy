import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let suite: [String: String] = [
  "tests/specs/shop.spec.ts": #"""
    import Tabs, { helper as aid } from '../screens/TabBar.js';
    import Shop from '../screens/Shop.js';
    import Dialog from '../screens/Dialog.js';

    describe('The shop', () => {
        beforeEach(async () => {
            await Tabs.openBasket();
            await Shop.waitForIsShown(true);
        });

        it('signs in', async () => {
            const user = 'jo@example.com';
            await Shop.signIn({ user, password: 'hunter2hunter2' });
            await Dialog.shown();
            await expect(await Dialog.text()).toContain('Welcome');
            await $('~OK').click();
            await Dialog.shown(false);
        });

        it('toggles and checks', async () => {
            await expect(await Shop.isOn()).toEqual(false);
            await Shop.toggle.click();
            await expect(await Shop.isOn()).toEqual(true);
            await expect(Shop.echo).toHaveText(expect.stringContaining('on'));
            await expect($('~sold-out')).not.toBeDisplayed();
            await driver.pause(1500);
        });

        it('does what nobody can import', async () => {
            await driver.touchId(true);
            await $('//*[@class="x"]/b').click();
            if (await $('~popup').isDisplayed()) { await $('~popup').click(); }
            while (true) { await aid(); }
            await expect(await Shop.price()).toBeGreaterThan(3);
        });

        it.skip('is skipped', async () => { await Shop.toggle.click(); });
        afterEach(async () => { await Shop.toggle.click(); });
    });
    """#,
  "tests/screens/Base.ts": """
    export default class Base {
        private selector: string;
        constructor (selector: string) { this.selector = selector; }
        async waitForIsShown (isShown = true): Promise<boolean | void> {
            return $(this.selector).waitForDisplayed({ reverse: !isShown });
        }
    }
    """,
  "tests/screens/Shop.ts": """
    import Base from './Base.js';
    const SELECTORS = { SCREEN: '~Shop-screen' };
    class Shop extends Base {
        constructor () { super(SELECTORS.SCREEN); }
        get user () {return $('~input-user');}
        private get password () {return $('~input-password');}
        private get go () {return $('~button-GO');}
        get toggle () {return $('~toggle');}
        get echo () {return $('~echo');}
        async isOn ():Promise<boolean> {
            return driver.isAndroid ? (await this.toggle.getAttribute('checked')) === 'true' : (await this.toggle.getText()) === '1';
        }
        async signIn ({ user, password }:{user:string; password:string;}) {
            await this.user.setValue(user);
            await this.password.setValue(password);
            if (await driver.isKeyboardShown()) { await $('~Shop-screen').click(); }
            await this.go.scrollIntoView();
            await this.go.click();
        }
        async price () { return (await $$('~price')).length; }
    }
    export default new Shop();
    """,
  "tests/screens/TabBar.ts": """
    export async function helper () {}
    export default class TabBar { static async openBasket () { await $('~Basket').click(); } }
    """,
  "tests/screens/Dialog.ts": """
    const S = { IOS: { ALERT: '-ios predicate string:type == \\'XCUIElementTypeAlert\\'' }, ANDROID: { TITLE: '//*[@text="t"]' } };
    class Dialog {
        static async shown (isShown = true) {
            const selector = driver.isAndroid ? S.ANDROID.TITLE : S.IOS.ALERT;
            return $(selector).waitForExist({ timeout: 11000, reverse: !isShown });
        }
        static async text ():Promise<string> { return $(S.IOS.ALERT).getText(); }
    }
    export default Dialog;
    """,
  "app/Button.tsx": "const Button = ({testID, text}) => <View {...testProperties(`button-${testID || text}`, true)}><Text>{text}</Text></View>;",
  "app/Shop.tsx": """
    <Button onPress={() => go(a > b)} text={busy ? 'WAIT' : 'GO'} />
    """,
]

@Suite struct ImportWDIOTests {
  private func run(app: Bool = true, platform: Platform = .ios) throws -> SuiteImport {
    try withProject(suite) { root in
      try WDIOSpecImporter.importSuite(at: root.appendingPathComponent("tests/specs"), target: ImportTarget(ios: "a.b", platform: platform),
                                       appSource: app ? root.appendingPathComponent("app") : nil)
    }
  }

  @Test func followsPageObjects() throws {
    let r = try run()
    try checkInvariants(r)
    #expect(r.steps(in: "Background") == ["Given the app is launched", "When I tap the \"Basket\" tab", "Then I should be on the \"Shop-screen\" screen"])
    #expect(r.steps(in: "signs in") == [
      "When I enter \"jo@example.com\" into the \"input-user\" field", "And I enter \"${password}\" into the \"input-password\" field", "And I tap \"GO\"",
      "Then I should see \"Welcome\"", "When I tap \"OK\"", "Then I should not see \"Welcome\"",
    ])
    #expect(r.step("Dialog.shown()")?.status == .runtime)
    #expect(r.playbooks[0].name == "shop")
    #expect(r.playbooks[0].source == "tests/specs/shop.spec.ts")
  }

  @Test func credentialsBecomeSecretReferences() throws {
    let r = try run()
    #expect(!r.playbooks[0].markdown.contains("hunter2"))
    #expect(!r.report().contains("hunter2"))
    let p = try PlaybookParser.parse(text: r.playbooks[0].markdown, path: "shop.feature.md")
    #expect(p.meta.data == ["password": "secret:shop-password"])
  }

  @Test func checksKeepTheirMeaning() throws {
    let r = try run()
    #expect(r.steps(in: "toggles and checks") == [
      "Then the \"toggle\" should be \"0\"", "When I tap \"toggle\"", "Then the \"toggle\" should be \"1\"", "And the \"echo\" should contain \"on\"",
      "And I should not see \"sold-out\"", "When I wait 1.5 seconds",
    ])
    // Not seeing an identifier proves nothing if the runtime never sees that identifier.
    #expect(r.step("not.toBeDisplayed")?.status == .partial)
    #expect(try run(platform: .android).steps(in: "toggles and checks").first == "Then the \"toggle\" should be \"false\"")
  }

  @Test func nothingIsDroppedSilently() throws {
    let r = try run()
    let odd = r.steps.filter { $0.scenario == "does what nobody can import" }
    #expect(odd.count == 5)
    #expect(odd.allSatisfy { $0.status == .unsupported && $0.steps.isEmpty })
    #expect(odd.map { $0.reasons[0].components(separatedBy: ":")[0] } ==
      ["not understood", "an XPath selector", "only runs under a condition", "code the importer cannot parse", "an expectation without playbook form"])
    #expect(r.steps.first { $0.scenario == "is skipped" }?.reasons == ["skipped in the source"])
    #expect(r.steps.first { $0.scenario == "Teardown" }?.status == .unsupported)
    // A scenario that lost its checks must not validate.
    #expect(r.playbooks[0].problems.contains { $0.contains("does what nobody can import") })
  }

  @Test func withoutTheAppSourceIdsStay() throws {
    #expect(try run(app: false).steps(in: "signs in").contains("And I tap \"button-GO\""))
  }

  @Test func selectors() {
    func e(_ s: String) -> UIElementRef { WDIOHost.element(s) }
    #expect(e("~a b").name == "a b")
    #expect(e("//*[@text=\"Go\"]").name == "Go")
    #expect(e("-ios predicate string:label == 'Go'").name == "Go")
    #expect(e("android=new UiSelector().text(\"Go\")").name == "Go")
    #expect(e("//*[@x=\"1\"]//*[@text=\"Go\"]").unusable != nil)
    #expect(e("-ios predicate string:label == 'Go' AND visible == 1").unusable != nil)
    #expect(e("#id").unusable != nil)
  }

  @Test func labels() {
    let l = AppLabels(text: "<Touch testID=\"x\">\n <Text style={a}>Save it</Text></Touch><Input testID=\"y\" /> <Text>No</Text> <Button testID=\"z\" title=\"Zed\" />")
    #expect(l.label(for: "x") == "Save it")
    #expect(l.label(for: "y") == nil)
    #expect(l.label(for: "z") == "Zed")
  }

  @Test func aFolderWithoutSpecsIsAnError() throws {
    try withProject(["a/b.ts": "const x = 1;"]) { root in
      #expect(throws: UnderstudyError.self) { try WDIOSpecImporter.importSuite(at: root.appendingPathComponent("a"), target: ImportTarget(ios: "a.b")) }
    }
  }
}

@Suite struct ImportedPlaybookTests {
  /// The two refined specs run in the acceptance proposal; here they only have to stay valid and pinned to their source.
  @Test func theRefinedSpecsValidate() throws {
    let dir = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("playbooks/wdio-specs")
    let expected = ["app.login": 2, "app.forms": 5]
    for (name, scenarios) in expected {
      let p = try PlaybookParser.parse(fileAt: dir.appendingPathComponent(name + ".feature.md"))
      #expect(PlaybookValidator.validate(p) == [])
      #expect(p.scenarios.count == scenarios)
      #expect(p.meta.source?.contains("993f1af009aba86f31beb26296b7bc40074eddbc/tests/specs/\(name).spec.ts") == true)
      #expect(p.scenarios.allSatisfy { $0.steps.last?.effectiveKeyword == .then })
    }
  }
}
