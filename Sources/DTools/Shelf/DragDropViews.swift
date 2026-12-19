import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drop destination (container that hosts the SwiftUI shelf)

/// Accepts files, file promises (Photos, Mail…), web links, images and text.
final class ShelfDropContainer: NSView {
    var onTargetChanged: ((Bool) -> Void)?
    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .png, .tiff]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        registerForDraggedTypes(types)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Ignore drags that start on our own shelf.
        if sender.draggingSource is ShelfDragSourceView { return [] }
        onTargetChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource is ShelfDragSourceView ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onTargetChanged?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onTargetChanged?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetChanged?(false)
        let pb = sender.draggingPasteboard
        let store = ShelfStore.shared

        // 1. Real files
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            store.add(urls: urls)
            return true
        }
        // 2. File promises (Photos, Mail attachments, browsers' images…)
        if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            let dest = store.storageDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            for r in receivers {
                r.receivePromisedFiles(atDestination: dest, options: [:], operationQueue: promiseQueue) { url, error in
                    guard error == nil else { return }
                    DispatchQueue.main.async { store.add(urls: [url], generated: true) }
                }
            }
            return true
        }
        // 3. Web links
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let link = urls.first, !link.isFileURL {
            store.importWebLink(link)
            return true
        }
        // 4. Images
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage], let img = images.first {
            store.importImage(img)
            return true
        }
        // 5. Text
        if let text = pb.string(forType: .string), !text.isEmpty {
            store.importText(text)
            return true
        }
        return false
    }
}

// MARK: - Drag source (drag items out of the shelf into any app)

final class ShelfDragSourceView: NSView, NSDraggingSource {
    var urls: () -> [URL] = { [] }
    var preview: () -> NSImage? = { nil }
    var onClick: (Int) -> Void = { _ in }
    var onDragEnded: (NSDragOperation) -> Void = { _ in }
    var onDragBegan: () -> Void = {}
    var contextMenu: () -> NSMenu? = { nil }

    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }

    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil { onClick(event.clickCount) }
        mouseDownEvent = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy > 16 else { return }
        mouseDownEvent = nil

        let list = urls()
        guard !list.isEmpty else { return }
        let image = preview() ?? NSWorkspace.shared.icon(forFile: list[0].path)
        let local = convert(event.locationInWindow, from: nil)
        let side: CGFloat = 56
        let items: [NSDraggingItem] = list.enumerated().map { idx, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let offset = CGFloat(min(idx, 4)) * 5
            let frame = NSRect(x: local.x - side / 2 + offset, y: local.y - side / 2 - offset, width: side, height: side)
            let img = idx == 0 ? image : NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(frame, contents: img)
            return item
        }
        onDragBegan()
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .stack
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded(operation)
    }
}

/// SwiftUI wrapper; place it as an overlay on a tile to make it draggable/clickable.
struct DragSource: NSViewRepresentable {
    var urls: () -> [URL]
    var preview: () -> NSImage? = { nil }
    var onClick: (Int) -> Void = { _ in }
    var onDragBegan: () -> Void = {}
    var onDragEnded: (NSDragOperation) -> Void = { _ in }
    var contextMenu: () -> NSMenu? = { nil }

    func makeNSView(context: Context) -> ShelfDragSourceView { ShelfDragSourceView() }

    func updateNSView(_ v: ShelfDragSourceView, context: Context) {
        v.urls = urls
        v.preview = preview
        v.onClick = onClick
        v.onDragBegan = onDragBegan
        v.onDragEnded = onDragEnded
        v.contextMenu = contextMenu
    }
}

/// NSMenu with closure-based items.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}


// MARK: - Popup menu button hosting a SwiftUI label

struct PopupMenuButton<Label: View>: NSViewRepresentable {
    let menu: () -> NSMenu
    let label: Label

    init(menu: @escaping () -> NSMenu, @ViewBuilder label: () -> Label) {
        self.menu = menu
        self.label = label()
    }

    func makeNSView(context: Context) -> PopupHostView {
        let v = PopupHostView()
        v.setLabel(AnyView(label))
        v.menuProvider = menu
        return v
    }

    func updateNSView(_ v: PopupHostView, context: Context) {
        v.setLabel(AnyView(label))
        v.menuProvider = menu
    }
}

final class PopupHostView: NSView {
    var menuProvider: () -> NSMenu = { NSMenu() }
    private var host: NSHostingView<AnyView>?

    func setLabel(_ view: AnyView) {
        if let host { host.rootView = view } else {
            let h = NSHostingView(rootView: view)
            h.translatesAutoresizingMaskIntoConstraints = false
            addSubview(h)
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: leadingAnchor), h.trailingAnchor.constraint(equalTo: trailingAnchor),
                h.topAnchor.constraint(equalTo: topAnchor), h.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            host = h
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { host?.fittingSize ?? NSSize(width: 60, height: 28) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let m = menuProvider()
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }
    override var isFlipped: Bool { true }
}

// MARK: - Shelves menu

enum ShelfMenus {
    static func shelvesMenu() -> NSMenu {
        let store = ShelfStore.shared
        let m = NSMenu()
        m.delegate = ShelfSharing.shared
        for s in store.shelves {
            let title = s.pinned ? s.name : "Shelf (temporary)"
            let item = ClosureMenuItem("\(title)  ·  \(s.items.count)", symbol: s.pinned ? "pin.fill" : "tray") {
                store.switchTo(s.id)
            }
            item.state = s.id == store.currentID ? .on : .off
            m.addItem(item)
        }
        m.addItem(.separator())
        if !store.current.pinned && !store.items.isEmpty {
            m.addItem(ClosureMenuItem("Pin These \(store.items.count) Items as…", symbol: "pin") {
                if let name = Prompt.text("Pin this shelf", message: "It will be kept after you restart.",
                                          placeholder: "e.g. Thesis figures", ok: "Pin") {
                    store.pinCurrent(as: name)
                }
            })
        }
        m.addItem(ClosureMenuItem("New Pinned Shelf…", symbol: "plus") {
            if let name = Prompt.text("New pinned shelf", placeholder: "e.g. Genwit clip", ok: "Create") {
                store.newPinnedShelf(named: name)
            }
        })
        if store.current.pinned {
            let id = store.currentID, name = store.current.name
            m.addItem(ClosureMenuItem("Rename “\(name)”…", symbol: "pencil") {
                if let new = Prompt.text("Rename shelf", initial: name, ok: "Rename") { store.rename(id, to: new) }
            })
            m.addItem(ClosureMenuItem("Delete “\(name)”", symbol: "trash") {
                let a = NSAlert()
                a.messageText = "Delete the shelf “\(name)”?"
                a.informativeText = "Your original files stay where they are. Files D-Tools created for this shelf are removed."
                a.addButton(withTitle: "Delete")
                a.addButton(withTitle: "Cancel")
                a.alertStyle = .warning
                NSApp.activate(ignoringOtherApps: true)
                if a.runModal() == .alertFirstButtonReturn { store.deleteShelf(id) }
            })
        }
        return m
    }

    /// "Move to Shelf ▸" for one item's context menu.
    static func addMoveToShelf(_ m: NSMenu, item: ShelfItem) {
        let store = ShelfStore.shared
        let others = store.shelves.filter { $0.id != store.currentID }
        guard !others.isEmpty else { return }
        let sub = NSMenu()
        for s in others {
            sub.addItem(ClosureMenuItem(s.pinned ? s.name : "Shelf (temporary)", symbol: s.pinned ? "pin.fill" : "tray") {
                store.move(item, to: s.id)
            })
        }
        let mi = NSMenuItem(title: "Move to Shelf", action: nil, keyEquivalent: "")
        mi.image = NSImage(systemSymbolName: "arrow.right.square", accessibilityDescription: nil)
        mi.submenu = sub
        m.insertItem(mi, at: max(0, m.items.count - 1))
    }
}
