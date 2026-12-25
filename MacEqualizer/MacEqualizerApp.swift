import AppKit
import SwiftUI

@main
struct MacEqualizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            EqualizerView(model: appDelegate.model)
        } label: {
            Image(systemName: "slider.vertical.3")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = EqualizerModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.updates.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Lepas tap & aggregate device supaya suara langsung kembali normal.
        model.shutdown()
    }
}
