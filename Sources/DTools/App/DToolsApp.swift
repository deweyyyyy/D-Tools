import SwiftUI
import AppKit

@main
struct DToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
        } label: {
            Image(systemName: "slider.horizontal.3")
                .accessibilityLabel("D-Tools")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Start services. Everything is event-driven (no polling timers).
        _ = AudioCenter.shared
        _ = FlexAccount.shared
        ShelfController.shared.start()
        _ = ShelfSharing.shared
        ScreenshotWatcher.shared.setEnabled(Prefs.shared.screenshotsToShelf)
        AppHotkeys.apply()
        Updater.shared.start()
        FinderServices.shared.register()
        DownloadWatcher.shared.start()
        PhoneAnywhere.shared.startIfEnabled()
        AccountDevices.shared.refresh()
    }

    /// dtools://auth?… (Google sign-in hand-back from d-tools.deweysworld.app/signin)
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { FlexAccount.shared.handle(url) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Always hand audio back to apps untouched.
        AudioCenter.shared.tearDownAllTaps()
        if PhoneAnywhere.shared.enabled { PhoneAnywhere.shared.clearPresence(); Thread.sleep(forTimeInterval: 0.3) }
    }
}

enum AppHotkeys {
    static func apply() {
        if Prefs.shared.hotkeysEnabled {
            Hotkeys.shared.register(id: 1, Hotkeys.flexDrop) { FinderSelection.sendToFlexDrop() }
            Hotkeys.shared.register(id: 2, Hotkeys.micMute) { MicMute.shared.toggle() }
        } else {
            Hotkeys.shared.unregister(id: 1)
            Hotkeys.shared.unregister(id: 2)
        }
    }
}
