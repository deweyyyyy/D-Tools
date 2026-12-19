import AppKit
import SwiftUI
import Combine

enum ShelfMode: Equatable {
    case hidden
    case peek        // small glass tab in the corner
    case expanded    // full shelf
}

/// Shared UI state for the floating shelf.
final class ShelfState: ObservableObject {
    @Published var mode: ShelfMode = .hidden
    @Published var isDropTarget = false
    @Published var systemDragActive = false
    @Published var hovering = false
    @Published var draggingOut = false
    @Published var holdOpen = false   // a share menu / sheet is showing
    @Published var corner: ShelfCorner = Prefs.shared.shelfCorner
}

/// Watches for drag-and-drop anywhere on screen and shows a Liquid Glass shelf in the chosen corner.
///
/// Battery: only listens to left-mouse *drag* events (none fire while you're not dragging).
/// The drag pasteboard is checked at most every 60 ms, and a tiny watchdog only runs during a drag.
final class ShelfController: NSObject {
    static let shared = ShelfController()

    let state = ShelfState()
    private let store = ShelfStore.shared
    private let prefs = Prefs.shared
    private var panel: NSPanel!
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var dragPBChange = NSPasteboard(name: .drag).changeCount
    private var lastPBCheck: TimeInterval = 0
    private var watchdog: Timer?
    private var collapseWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()
    private var lastScreen: NSScreen?
    private var hints: [ShelfCorner: NSPanel] = [:]

    static let peekSize = NSSize(width: 64, height: 64)
    static let expandedSize = NSSize(width: 300, height: 340)
    static let inset: CGFloat = 10

    func start() {
        buildPanel()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] e in
            self?.handle(e)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] e in
            self?.handle(e); return e
        }

        // React to state changes.
        state.$hovering.removeDuplicates().sink { [weak self] h in
            if h { self?.expand() } else { self?.scheduleCollapse() }
        }.store(in: &bag)
        state.$isDropTarget.removeDuplicates().sink { [weak self] t in
            if t { self?.expand() }
        }.store(in: &bag)
        store.$items.map(\.isEmpty).removeDuplicates().dropFirst().sink { [weak self] empty in
            guard let self else { return }
            if empty && !self.state.systemDragActive && !self.state.hovering { self.setMode(.hidden) }
        }.store(in: &bag)
        prefs.$shelfCorner.dropFirst().sink { [weak self] c in
            DispatchQueue.main.async { self?.state.corner = c; self?.reposition(animated: true) }
        }.store(in: &bag)
        prefs.$shelfEnabled.dropFirst().sink { [weak self] on in
            if !on { self?.setMode(.hidden) }
        }.store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.reposition(animated: false)
        }
    }

    // MARK: Panel

    private func buildPanel() {
        let p = ShelfPanel(contentRect: NSRect(origin: .zero, size: Self.peekSize),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.animationBehavior = .utilityWindow

        let container = ShelfDropContainer(frame: p.contentLayoutRect)
        container.autoresizingMask = [.width, .height]
        container.onTargetChanged = { [weak self] t in self?.state.isDropTarget = t }

        let host = NSHostingView(rootView: ShelfView(controller: self, state: state, store: store, prefs: prefs))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        p.contentView = container
        panel = p
    }

    func show() {
        guard prefs.shelfEnabled else { return }
        setMode(store.isEmpty ? .peek : .expanded)
    }

    func toggle() {
        if state.mode == .hidden { show(); expand() } else { setMode(.hidden) }
    }

    func expand() {
        collapseWork?.cancel()
        if state.mode != .hidden || state.systemDragActive || !store.isEmpty { setMode(.expanded) }
    }

    func scheduleCollapse(after delay: TimeInterval = 0.7) {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.hovering, !self.state.isDropTarget, !self.state.draggingOut, !self.state.holdOpen else { return }
            if self.state.systemDragActive {
                self.setMode(.peek)
            } else {
                self.setMode(self.store.isEmpty ? .hidden : .peek)
            }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setMode(_ mode: ShelfMode) {
        guard mode != state.mode || mode == .hidden else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { state.mode = mode }
        if mode == .hidden {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.state.mode == .hidden else { return }
                self.panel.orderOut(nil)
            })
            return
        }
        if !panel.isVisible {
            lastScreen = screenUnderMouse()
            panel.alphaValue = 0
            panel.setFrame(frame(for: mode), display: false)
            panel.orderFrontRegardless()
        }
        reposition(animated: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    private func reposition(animated: Bool) {
        guard state.mode != .hidden else { return }
        let f = frame(for: state.mode)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().setFrame(f, display: true)
            }
        } else {
            panel.setFrame(f, display: true)
        }
    }

    private func screenUnderMouse() -> NSScreen {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func frame(for mode: ShelfMode) -> NSRect {
        let size = mode == .expanded ? Self.expandedSize : Self.peekSize
        let vf = (lastScreen ?? screenUnderMouse()).visibleFrame
        let c = state.corner
        let x = c.isLeft ? vf.minX + Self.inset : vf.maxX - size.width - Self.inset
        let y = c.isTop ? vf.maxY - size.height - Self.inset : vf.minY + Self.inset
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The corner point on the current screen (used for the "magnetic" expand).
    private func cornerPoint(on screen: NSScreen, _ c: ShelfCorner) -> NSPoint {
        let vf = screen.visibleFrame
        return NSPoint(x: c.isLeft ? vf.minX : vf.maxX, y: c.isTop ? vf.maxY : vf.minY)
    }

    // MARK: Global drag detection

    private func handle(_ e: NSEvent) {
        guard prefs.shelfEnabled else { return }
        switch e.type {
        case .leftMouseDragged:
            if !state.systemDragActive {
                let now = ProcessInfo.processInfo.systemUptime
                guard now - lastPBCheck > 0.06 else { return }
                lastPBCheck = now
                let cc = NSPasteboard(name: .drag).changeCount
                guard cc != dragPBChange else { return }
                dragPBChange = cc
                if state.draggingOut { return } // our own drag
                beginSystemDrag()
            } else {
                trackProximity()
            }
        case .leftMouseUp:
            if state.systemDragActive { endSystemDrag() }
            dragPBChange = NSPasteboard(name: .drag).changeCount
        default: break
        }
    }

    private func beginSystemDrag() {
        state.systemDragActive = true
        lastScreen = screenUnderMouse()
        if state.mode == .hidden { setMode(.peek) } else { reposition(animated: true) }
        showHints()
        // Watchdog: some drags swallow the mouse-up event. Runs only while dragging.
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons & 1 == 0 { self?.endSystemDrag() }
        }
        watchdog?.tolerance = 0.15
    }

    private func trackProximity() {
        let screen = screenUnderMouse()
        if screen != lastScreen {
            lastScreen = screen
            reposition(animated: true)
        }
        let m = NSEvent.mouseLocation
        if prefs.shelfAnyCorner {
            // Nearest corner wins: the shelf jumps there and opens.
            let nearest = ShelfCorner.allCases.min { a, b in
                let pa = cornerPoint(on: screen, a), pb = cornerPoint(on: screen, b)
                return hypot(m.x - pa.x, m.y - pa.y) < hypot(m.x - pb.x, m.y - pb.y)
            }!
            let p = cornerPoint(on: screen, nearest)
            if hypot(m.x - p.x, m.y - p.y) < 220 && nearest != state.corner {
                moveShelf(to: nearest)
            }
        }
        let c = cornerPoint(on: screen, state.corner)
        let dist = hypot(m.x - c.x, m.y - c.y)
        if dist < 220 { expand() }
        else if state.mode == .expanded && !state.isDropTarget && dist > 380 { scheduleCollapse(after: 0.25) }
    }

    private func endSystemDrag() {
        watchdog?.invalidate()
        watchdog = nil
        guard state.systemDragActive else { return }
        state.systemDragActive = false
        hideHints()
        dragPBChange = NSPasteboard(name: .drag).changeCount
        scheduleCollapse(after: store.isEmpty ? 0.35 : 1.2)
    }

    // MARK: Any-corner hints

    private func moveShelf(to corner: ShelfCorner) {
        state.corner = corner
        panel.alphaValue = 0
        panel.setFrame(frame(for: state.mode == .hidden ? .peek : state.mode), display: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
        showHints()
    }

    private func showHints() {
        guard prefs.shelfAnyCorner, state.systemDragActive else { hideHints(); return }
        let vf = (lastScreen ?? screenUnderMouse()).visibleFrame
        let size = Self.peekSize
        for c in ShelfCorner.allCases {
            if c == state.corner { hints[c]?.orderOut(nil); continue }
            let p = hints[c] ?? makeHint()
            hints[c] = p
            let x = c.isLeft ? vf.minX + Self.inset : vf.maxX - size.width - Self.inset
            let y = c.isTop ? vf.maxY - size.height - Self.inset : vf.minY + Self.inset
            p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            if !p.isVisible {
                p.alphaValue = 0
                p.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.2; p.animator().alphaValue = 0.8 }
            }
        }
    }

    private func hideHints() {
        for p in hints.values where p.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                p.animator().alphaValue = 0
            }, completionHandler: { p.orderOut(nil) })
        }
    }

    private func makeHint() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.peekSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.contentView = NSHostingView(rootView: ShelfHintView())
        return p
    }

    /// Briefly shows the expanded shelf (after screenshots, quick actions, received files).
    func reveal() {
        guard prefs.shelfEnabled else { return }
        lastScreen = screenUnderMouse()
        if state.mode == .hidden { setMode(.peek) }
        setMode(.expanded)
        scheduleCollapse(after: 3)
    }

    func holdOpen(_ on: Bool) {
        state.holdOpen = on
        if on { collapseWork?.cancel() } else if !state.hovering { scheduleCollapse(after: 1.0) }
    }

    // MARK: Drag-out bookkeeping

    func dragOutBegan() {
        state.draggingOut = true
        dragPBChange = NSPasteboard(name: .drag).changeCount + 1
    }

    func dragOutEnded(items: [ShelfItem], operation: NSDragOperation) {
        state.draggingOut = false
        dragPBChange = NSPasteboard(name: .drag).changeCount
        if operation.contains(.move) || operation.contains(.delete) || (prefs.removeAfterDragOut && operation != []) {
            store.remove(ids: Set(items.map(\.id)))
        }
        store.pruneMissing()
        if !state.hovering { scheduleCollapse(after: 0.6) }
    }
}

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
