import SwiftUI

@main
struct DSHApp: App {
    @StateObject private var store = Store.shared
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(store)
        }
    }
}
