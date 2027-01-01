import SwiftUI

@main
struct AgQuotaApp: App {
    @StateObject private var store = QuotaStore()

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
    }
}
