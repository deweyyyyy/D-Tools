import AppKit
import SwiftUI

/// Sharing for shelf items: macOS share menu, AirDrop, and the user's Shortcuts
/// (e.g. "Send to FlexDrop"), all from one consistent NSMenu.
final class ShelfSharing: NSObject, NSSharingServicePickerDelegate, NSMenuDelegate {
    static let shared = ShelfSharing()

    /// Cached names from `shortcuts list` (refreshed in the background, never blocks the UI).
    private(set) var shortcutNames: [String] = []
    private var pickers: [NSSharingServicePicker] = []   // keep pickers alive while their menu is open
    private let favoriteKeywords = ["flexdrop", "drop", "upload", "share"]

    override init() {
        super.init()
        refreshShortcuts()
    }

    func refreshShortcuts() {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["list"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            do { try p.run() } catch { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let names = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            DispatchQueue.main.async { self.shortcutNames = names }
        }
    }

    /// Shortcuts that look like upload/share flows (FlexDrop first), shown at the top level.
    private var featuredShortcuts: [String] {
        let f = shortcutNames.filter { n in
            !n.lowercased().contains("flexdrop") && favoriteKeywords.contains { n.lowercased().contains($0) }
        }
        return f.sorted().prefix(3).map { $0 }
    }

    /// Builds the full share menu for some files.
    func menu(for urls: [URL], includeFileActions: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        guard !urls.isEmpty else { return menu }

        let fd = ClosureMenuItem(urls.count > 1 ? "Send \(urls.count) to FlexDrop" : "Send to FlexDrop", symbol: "paperplane.fill") {
            ShelfController.shared.holdOpen(false)
            FlexDropCenter.shared.send(urls)
        }
        menu.addItem(fd)
        menu.addItem(ClosureMenuItem("FlexDrop with Options…", symbol: "slider.horizontal.3") {
            ShelfController.shared.holdOpen(false)
            FlexDropCenter.shared.sendWithOptions(urls)
        })
        MainActor.assumeIsolated {
            let devices = AccountDevices.shared
            guard devices.active, !devices.devices.isEmpty else { return }
            let sub = NSMenu()
            for d in devices.devices {
                let title = d.name + (devices.sameWiFi(d) ? "  ·  Same Wi-Fi" : d.online ? "" : "  ·  offline")
                sub.addItem(ClosureMenuItem(title, symbol: d.symbol) {
                    ShelfController.shared.holdOpen(false)
                    MainActor.assumeIsolated { AccountDevices.shared.send(urls, to: d) }
                })
            }
            let mi = NSMenuItem(title: "Send to My Device", action: nil, keyEquivalent: "")
            mi.image = NSImage(systemSymbolName: "laptopcomputer.and.iphone", accessibilityDescription: nil)
            mi.submenu = sub
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        menu.addItem(QuickActions.menuItem(for: urls))
        menu.addItem(.separator())

        // Standard macOS share submenu (Messages, Mail, Notes, AirDrop, …)
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        pickers = [picker]
        let shareItem = picker.standardShareMenuItem
        shareItem.title = urls.count > 1 ? "Share \(urls.count) Items" : "Share"
        shareItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        menu.addItem(shareItem)

        if let airdrop = NSSharingService(named: .sendViaAirDrop), airdrop.canPerform(withItems: urls) {
            menu.addItem(ClosureMenuItem("AirDrop", symbol: "airplayaudio") {
                ShelfController.shared.holdOpen(false)
                airdrop.perform(withItems: urls)
            })
        }

        menu.addItem(ClosureMenuItem("Copy", symbol: "doc.on.doc") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
        })

        // Shortcuts
        let featured = featuredShortcuts
        if !shortcutNames.isEmpty {
            menu.addItem(.separator())
            for name in featured {
                menu.addItem(ClosureMenuItem(name, symbol: "bolt.fill") { [weak self] in self?.run(shortcut: name, with: urls) })
            }
            let others = shortcutNames.filter { !featured.contains($0) }
            if !others.isEmpty {
                let sub = NSMenu()
                for name in others {
                    sub.addItem(ClosureMenuItem(name) { [weak self] in self?.run(shortcut: name, with: urls) })
                }
                let item = NSMenuItem(title: "Run Shortcut", action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "square.stack.3d.down.right", accessibilityDescription: nil)
                item.submenu = sub
                menu.addItem(item)
            }
        }

        if includeFileActions, let first = urls.first, urls.count == 1 {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Open", symbol: "arrow.up.forward.app") { NSWorkspace.shared.open(first) })
            menu.addItem(ClosureMenuItem("Show in Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([first])
            })
        }
        refreshShortcuts() // keep the list fresh for next time
        return menu
    }

    func run(shortcut name: String, with urls: [URL]) {
        ShelfController.shared.holdOpen(false)
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", name] + urls.flatMap { ["-i", $0.path] }
            p.standardOutput = Pipe()
            let err = Pipe()
            p.standardError = err
            do {
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus != 0 {
                    let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    DispatchQueue.main.async { Self.showError("“\(name)” didn’t finish.", detail: msg) }
                }
            } catch {
                DispatchQueue.main.async { Self.showError("Couldn’t run “\(name)”.", detail: error.localizedDescription) }
            }
        }
    }

    private static func showError(_ title: String, detail: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        a.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // Keep the shelf open while a menu or share sheet is up.
    func menuWillOpen(_ menu: NSMenu) { ShelfController.shared.holdOpen(true) }
    func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ShelfController.shared.holdOpen(false) }
    }
    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        ShelfController.shared.holdOpen(false)
    }
}

/// A round share button that pops the share menu for the given files.
struct ShareMenuButton: NSViewRepresentable {
    var urls: () -> [URL]

    func makeNSView(context: Context) -> ShareButtonView { ShareButtonView() }
    func updateNSView(_ v: ShareButtonView, context: Context) { v.urls = urls }
}

final class ShareButtonView: NSView {
    var urls: () -> [URL] = { [] }
    private var pressed = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private let icon = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Share"
        icon.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        icon.contentTintColor = .labelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1)
        ])
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSColor.labelColor.withAlphaComponent(pressed ? 0.16 : (hovering ? 0.12 : 0.08)).setFill()
        NSBezierPath(ovalIn: r).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let list = urls()
        guard !list.isEmpty else { NSSound.beep(); return }
        pressed = true
        let menu = ShelfSharing.shared.menu(for: list)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
        pressed = false
    }

    override var isFlipped: Bool { true }
}
