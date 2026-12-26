// A UI-test bundle needs an app to belong to. This one does nothing and is never brought to the front.
import SwiftUI

@main struct HostApp: App {
  var body: some Scene { WindowGroup { Text("UI tree reader host") } }
}
