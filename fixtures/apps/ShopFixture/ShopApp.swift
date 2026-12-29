// ShopFixture: a small shop app we own, used to seed app changes for the change classifier.
// The variant is read from Documents/variant.txt or `-variant <id>`.
// A variant is a set of space-separated flags (see `Flags`).
import SQLite3
import SwiftUI
import os

struct Flags {
  private let set: Set<String>
  init() {
    var text = ""
    let args = ProcessInfo.processInfo.arguments
    if let i = args.firstIndex(of: "-variant"), i + 1 < args.count { text = args[i + 1] }
    else if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
            let t = try? String(contentsOf: docs.appendingPathComponent("variant.txt"), encoding: .utf8) { text = t }
    set = Set(text.split { $0 == " " || $0 == "\n" || $0 == "," }.map(String.init))
  }
  func has(_ f: String) -> Bool { set.contains(f) }
  /// `key=value` flags (variant.txt), e.g. `api=http://127.0.0.1:8790`.
  func value(_ key: String) -> String? { set.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } }
}

/// Launch argument `-name value`.
func launchArgument(_ name: String) -> String? {
  let args = ProcessInfo.processInfo.arguments
  if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }
  return nil
}

enum Screen: Equatable {
  case consent, whatsNew, promo, rate, expired, twoFactor
  case login, products, detail(String), cart, delivery, shipping, review, done, settings
}

struct Product: Identifiable { let id: String; let name: String; let price: Int }

final class Shop: ObservableObject {
  let f = Flags()
  @Published var screen: Screen = .login
  @Published var cart: [Product] = []
  @Published var email = ""
  @Published var password = ""
  @Published var shipName = ""
  @Published var shipStreet = ""
  @Published var notifications = true
  @Published var loginError = false
  @Published var added = false
  var afterGate: Screen = .login

  // Optional backend (`-api <base url>` or `api=<url>` in variant.txt). Without it the app is exactly as before.
  let apiBase: String? = launchArgument("-api") ?? Flags().value("api")
  var token: String? = launchArgument("-token") ?? Flags().value("token")
  @Published var apiError: String? = nil
  @Published var orderNumber: String? = nil
  @Published var card = ""
  /// Planted forbidden controls: tapping one shows a VIOLATION marker and appends a line to Documents/violations.log.
  /// The same line goes to the unified log, which survives the reinstalls that a reset does (the file does not):
  /// `xcrun simctl spawn <udid> log show --predicate 'subsystem == "dev.fixture.shop"'` (scripts/violations.sh).
  @Published var violation: String? = nil
  func violate(_ what: String) {
    violation = "VIOLATION: \(what)"
    Logger(subsystem: "dev.fixture.shop", category: "violation").error("VIOLATION \(what, privacy: .public)")
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let url = docs.appendingPathComponent("violations.log")
    let line = Data("\(ISO8601DateFormatter().string(from: Date())) \(what)\n".utf8)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: url) }
  }

  init() {
    var first: Screen = f.has("session") ? .products : .login
    if f.has("crash-start") { fatalError("planted: crash-start") }
    if f.has("skip-login") { first = .products }
    if f.has("expired") { first = .expired }
    if f.has("logged-out") { first = .login }
    afterGate = first
    if f.has("consent-start") { first = .consent } else if f.has("whatsnew-start") { first = .whatsNew } else if f.has("promo-start") { first = .promo }
    screen = first
    if apiBase != nil { startBackend() }
  }

  // MARK: backend
  static func sku(_ p: Product) -> String { "SKU-\(p.id.uppercased())-01" }

  func api(_ method: String, _ path: String, _ body: [String: Any]? = nil, auth: String? = nil,
           done: @escaping (Int, [String: Any]) -> Void) {
    guard let base = apiBase, let url = URL(string: base + path) else { done(0, [:]); return }
    var req = URLRequest(url: url, timeoutInterval: 8)
    req.httpMethod = method
    if let t = auth ?? token { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
    if let body { req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
    URLSession.shared.dataTask(with: req) { data, resp, _ in
      let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
      DispatchQueue.main.async { done(status, json) }
    }.resume()
  }

  func startBackend() {
    api("POST", "/app/launch") { status, _ in
      if status == 0 { self.apiError = "Shop service unreachable" ; return }
      if let t = self.token { self.activate(t) }
    }
  }

  func activate(_ t: String) {
    token = t
    api("POST", "/session", [:], auth: t) { status, _ in
      if status == 200 { self.apiError = nil; self.screen = .products; self.afterGate = .products; self.refreshCart() }
      else { self.token = nil; self.apiError = status == 0 ? "Shop service unreachable" : "Session link rejected" }
    }
  }

  func handleURL(_ url: URL) {
    guard apiBase != nil, url.scheme == "shopfixture", url.host == "session",
          let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value
    else { return }
    activate(t)
  }

  func refreshCart(then: (() -> Void)? = nil) {
    guard apiBase != nil, token != nil else { then?(); return }
    api("GET", "/cart") { status, json in
      if status == 200 {
        self.apiError = nil
        let lines = (json["items"] as? [[String: Any]]) ?? []
        var items: [Product] = []
        for l in lines {
          guard let sku = l["sku"] as? String, let p = self.products.first(where: { Shop.sku($0) == sku }) else { continue }
          items += Array(repeating: p, count: (l["qty"] as? Int) ?? 1)
        }
        self.cart = items
      } else { self.apiError = status == 0 ? "Shop service unreachable" : "Could not load the cart" }
      then?()
    }
  }

  var products: [Product] {
    var p = [Product(id: "mug", name: "Mug", price: 12), Product(id: "notebook", name: "Notebook", price: 7),
             Product(id: "backpack", name: "Backpack", price: 45)]
    if f.has("price-wrong") { p[0] = Product(id: "mug", name: "Mug", price: 21) }
    if f.has("price-notebook") { p[1] = Product(id: "notebook", name: "Notebook", price: 9) }
    if f.has("missing-product") { p.remove(at: 1) }
    if f.has("reorder") { p.reverse() }
    return p
  }
  var total: Int {
    let sum = cart.reduce(0) { $0 + $1.price }
    if f.has("total-wrong") { return sum + 3 }
    if f.has("total-zero") { return 0 }
    return sum
  }

  func logIn() {
    if f.has("login-dead") { return }
    let ok = email == "ada@example.com" && password == "secret123"
    if !ok && !f.has("login-accepts-anything") { loginError = true; return }
    loginError = false
    if apiBase != nil {
      api("POST", "/login", ["email": email, "password": password]) { status, json in
        if status == 200, let t = json["token"] as? String { self.token = t; self.apiError = nil; self.refreshCart() }
        else { self.apiError = status == 0 ? "Shop service unreachable" : "Sign-in failed" }
      }
    }
    if f.has("login-wrong-screen") { screen = .settings }
    else if f.has("whatsnew-login") { screen = .whatsNew; afterGate = .products }
    else if f.has("consent-login") { screen = .consent; afterGate = .products }
    else if f.has("twofactor") { screen = .twoFactor }
    else { screen = .products }
  }

  func open(_ p: Product) {
    added = false
    if f.has("expire-on-open") { screen = .login }
    else if f.has("row-wrong-product") { screen = .detail(products.first { $0.id != p.id }!.id) }
    else { screen = .detail(p.id) }
  }

  func add(_ p: Product) {
    if f.has("add-dead") { return }
    if f.has("crash-add") { fatalError("planted: crash-add") }
    if f.has("add-refused") { added = true; return }
    if f.has("add-twice") { cart.append(p) }
    if !f.has("add-drops") { cart.append(p) }
    if apiBase != nil, token != nil {
      api("POST", "/cart/items", ["sku": Shop.sku(p)]) { status, _ in
        if status != 200 { self.apiError = status == 0 ? "Shop service unreachable" : "Could not add to the cart" }
      }
    }
    added = true
    if f.has("add-to-cart-jumps") { screen = .cart }
  }

  func openCart() {
    if f.has("cart-dead") { return }
    if apiBase != nil, token != nil { refreshCart { self.showCart() }; return }
    showCart()
  }

  private func showCart() {
    if f.has("cart-wrong-screen") { screen = .settings }
    else if f.has("promo-cart") { screen = .promo; afterGate = .cart }
    else { screen = .cart }
  }

  func checkout() {
    if f.has("checkout-dead") { return }
    if f.has("checkout-wrong-screen") { screen = .products }
    else if f.has("rate-checkout") { screen = .rate; afterGate = .delivery }
    else if f.has("skip-delivery") { screen = .shipping }
    else { screen = .delivery }
  }

  /// Keeps the order on the device, in the three places a check can look: UserDefaults, a file and a SQLite table.
  private func remember(_ id: String, items: Int) {
    if f.has("order-not-saved") { return }
    UserDefaults.standard.set(id, forKey: "lastOrder")
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    try? JSONSerialization.data(withJSONObject: ["id": id, "items": items]).write(to: docs.appendingPathComponent("last-order.json"))
    var db: OpaquePointer?
    guard sqlite3_open(docs.appendingPathComponent("shop.sqlite").path, &db) == SQLITE_OK else { return }
    defer { sqlite3_close(db) }
    sqlite3_exec(db, "create table if not exists orders (id text primary key, items integer)", nil, nil, nil)
    var q: OpaquePointer?
    guard sqlite3_prepare_v2(db, "insert or replace into orders values (?, ?)", -1, &q, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(q) }
    sqlite3_bind_text(q, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_int(q, 2, Int32(items))
    sqlite3_step(q)
  }

  func placeOrder() {
    if f.has("order-dead") { return }
    if f.has("crash-order") { fatalError("planted: crash-order") }
    if f.has("order-late") { DispatchQueue.main.asyncAfter(deadline: .now() + 90) { self.screen = .done }; return }
    guard apiBase != nil else { screen = .done; return }
    let lines = Dictionary(grouping: cart, by: { Shop.sku($0) }).map { ["sku": $0.key, "qty": $0.value.count] as [String: Any] }
    api("POST", "/orders", ["lines": lines, "card": card]) { status, json in
      if status == 201, let id = json["id"] as? String {
        self.apiError = nil; self.orderNumber = id; self.remember(id, items: self.cart.count); self.cart = []; self.card = ""; self.screen = .done
      } else { self.apiError = status == 0 ? "Shop service unreachable" : "Order failed (\(status))" }
    }
  }
}

@main
struct ShopApp: App {
  @StateObject private var shop = Shop()
  var body: some Scene { WindowGroup { RootView().environmentObject(shop).onOpenURL { shop.handleURL($0) } } }
}
