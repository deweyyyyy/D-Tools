import AppKit
import SwiftUI

/// A small Liquid Glass pill at the top of the screen for quick feedback
/// ("Text copied", "Compressing 3 images…").
final class HUD {
    static let shared = HUD()
    private var panel: NSPanel?
    private let model = HUDModel()
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, symbol: String = "checkmark.circle.fill", spinning: Bool = false, duration: TimeInterval = 1.8) {
        model.text = text
        model.symbol = symbol
        model.spinning = spinning
        let p = panel ?? make()
        panel = p
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let size = NSSize(width: 360, height: 56)
        let vf = screen.visibleFrame
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 12, width: size.width, height: size.height), display: true)
        if !p.isVisible {
            p.alphaValue = 0
            p.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; p.animator().alphaValue = 1 }
        hideWork?.cancel()
        guard !spinning else { return }
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: w)
    }

    func hide() {
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 },
                                            completionHandler: { p.orderOut(nil) })
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: HUDView(model: model))
        return p
    }
}

final class HUDModel: ObservableObject {
    @Published var text = ""
    @Published var symbol = "checkmark.circle.fill"
    @Published var spinning = false
}

struct HUDView: View {
    @ObservedObject var model: HUDModel
    var body: some View {
        HStack(spacing: 8) {
            if model.spinning {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.accentColor)
            }
            Text(model.text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .dGlass(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Asks for a short text (shelf names, passwords, PINs) in a standard alert.
enum Prompt {
    static func text(_ title: String, message: String = "", placeholder: String = "", initial: String = "",
                     ok: String = "OK", secure: Bool = false) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        let field: NSTextField = secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
                                        : NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        a.accessoryView = field
        a.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        ShelfController.shared.holdOpen(true)
        defer { ShelfController.shared.holdOpen(false) }
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}
