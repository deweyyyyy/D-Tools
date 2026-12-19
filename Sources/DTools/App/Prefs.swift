import Foundation
import ServiceManagement
import Combine

enum ShelfCorner: String, CaseIterable, Identifiable, Codable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }
    var isTop: Bool { self == .topLeft || self == .topRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
}

final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    @Published var shelfEnabled: Bool { didSet { d.set(shelfEnabled, forKey: "shelfEnabled") } }
    @Published var shelfCorner: ShelfCorner { didSet { d.set(shelfCorner.rawValue, forKey: "shelfCorner") } }
    @Published var removeAfterDragOut: Bool { didSet { d.set(removeAfterDragOut, forKey: "removeAfterDragOut") } }
    @Published var shelfAnyCorner: Bool { didSet { d.set(shelfAnyCorner, forKey: "shelfAnyCorner") } }
    @Published var screenshotsToShelf: Bool {
        didSet { d.set(screenshotsToShelf, forKey: "screenshotsToShelf"); ScreenshotWatcher.shared.setEnabled(screenshotsToShelf) }
    }
    @Published var screenshotFolder: String {
        didSet { d.set(screenshotFolder, forKey: "screenshotFolder"); ScreenshotWatcher.shared.restart() }
    }
    @Published var hotkeysEnabled: Bool { didSet { d.set(hotkeysEnabled, forKey: "hotkeysEnabled"); AppHotkeys.apply() } }
    @Published var autoUpdate: Bool { didSet { d.set(autoUpdate, forKey: "autoUpdate") } }
    @Published var updateFeedURL: String { didSet { d.set(updateFeedURL, forKey: "updateFeedURL") } }
    /// FlexDrop defaults: "1h" | "1d" | "7d"
    @Published var flexTTL: String { didSet { d.set(flexTTL, forKey: "flexTTL") } }
    @Published var flexBurn: Bool { didSet { d.set(flexBurn, forKey: "flexBurn") } }
    @Published var allowBoost: Bool { didSet { d.set(allowBoost, forKey: "allowBoost") } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("D-Tools: launch at login failed: \(error)")
            }
        }
    }

    private init() {
        d.register(defaults: [
            "shelfEnabled": true,
            "shelfCorner": ShelfCorner.topRight.rawValue,
            "removeAfterDragOut": false,
            "shelfAnyCorner": true,
            "screenshotsToShelf": true,
            "hotkeysEnabled": true,
            "screenshotFolder": NSHomeDirectory() + "/Desktop/Capture",
            "autoUpdate": true,
            "updateFeedURL": "https://d-tools.deweysworld.app/latest.json",
            "flexTTL": "7d",
            "flexBurn": false,
            "allowBoost": true
        ])
        shelfEnabled = d.bool(forKey: "shelfEnabled")
        shelfCorner = ShelfCorner(rawValue: d.string(forKey: "shelfCorner") ?? "") ?? .topRight
        removeAfterDragOut = d.bool(forKey: "removeAfterDragOut")
        shelfAnyCorner = d.bool(forKey: "shelfAnyCorner")
        screenshotsToShelf = d.bool(forKey: "screenshotsToShelf")
        hotkeysEnabled = d.bool(forKey: "hotkeysEnabled")
        screenshotFolder = d.string(forKey: "screenshotFolder") ?? ""
        autoUpdate = d.bool(forKey: "autoUpdate")
        updateFeedURL = d.string(forKey: "updateFeedURL") ?? ""
        flexTTL = d.string(forKey: "flexTTL") ?? "7d"
        flexBurn = d.bool(forKey: "flexBurn")
        allowBoost = d.bool(forKey: "allowBoost")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
