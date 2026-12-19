import AppKit
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers
import FlexDropKit
import UserNotifications

// MARK: - Center (state + window)

final class FlexDropCenter: ObservableObject {
    static let shared = FlexDropCenter()
    private let api = FlexDropAPI()

    enum Phase: Equatable {
        case idle
        case options
        case uploading(Double, String)
        case done
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var pending: [URL] = []
    @Published var results: [FlexDropResult] = []
    @Published var selectedPin: String?
    @Published var toast: String?
    @Published var note: String?
    @Published private(set) var history: [FlexDropResult] = []

    // Options form (defaults from Settings; remembered when changed)
    @Published var optTTL: String = Prefs.shared.flexTTL
    @Published var optBurn: Bool = Prefs.shared.flexBurn
    @Published var optPassword: String = ""
    @Published var optOnePin: Bool = true

    private var window: NSWindow?
    private var toastWork: DispatchWorkItem?

    private init() {
        if let d = UserDefaults.standard.data(forKey: "flexdropHistory"),
           let h = try? JSONDecoder().decode([FlexDropResult].self, from: d) {
            history = h.filter { $0.expiresAt > Date() }
        }
    }

    var current: FlexDropResult? { results.first { $0.pin == selectedPin } ?? results.first }

    // MARK: Sending

    /// Upload right away with the default options (shelf button, menu, ⌥⌘D).
    func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pending = urls
        optTTL = Prefs.shared.flexTTL
        optBurn = Prefs.shared.flexBurn
        optPassword = ""
        optOnePin = urls.count > 1
        showWindow()
        upload()
    }

    /// Show the options form first (expiry, burn after read, password, one PIN).
    func sendWithOptions(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pending = urls
        optTTL = Prefs.shared.flexTTL
        optBurn = Prefs.shared.flexBurn
        optPassword = ""
        optOnePin = urls.count > 1
        note = nil
        withAnimation(.snappy) { phase = .options }
        showWindow()
    }

    func upload() {
        let urls = pending
        guard !urls.isEmpty else { return }
        Prefs.shared.flexTTL = optTTL
        Prefs.shared.flexBurn = optBurn
        let opts = FlexDropOptions(ttl: optTTL, burn: optBurn, password: optPassword.count >= 4 ? optPassword : "",
                                   onePin: optOnePin)
        let sizes = urls.map { u in Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let limit = FlexAccount.shared.signedIn ? FlexDropAPI.signedInLimit : FlexDropAPI.chunkedLimit
        if let i = sizes.firstIndex(where: { $0 > limit }) {
            if FlexAccount.shared.signedIn || sizes[i] > FlexDropAPI.signedInLimit {
                fail("“\(urls[i].lastPathComponent)” is over \(limit / 1_048_576) MB, the FlexDrop limit.")
            } else {
                fail("“\(urls[i].lastPathComponent)” is over 200 MB. Sign in with Google to send files up to 500 MB.")
            }
            return
        }
        let total = max(1, sizes.reduce(0, +))
        let label = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        note = nil
        withAnimation(.snappy) { phase = .uploading(0, label) }

        Task { [api] in
            var sent: Int64 = 0
            let bump: (Int64) -> Void = { n in
                sent += n
                let p = min(0.99, Double(sent) / Double(total))
                DispatchQueue.main.async { self.phase = .uploading(p, label) }
            }
            let small = zip(urls, sizes).filter { $0.1 <= FlexDropAPI.singleLimit }.map(\.0)
            let large = zip(urls, sizes).filter { $0.1 > FlexDropAPI.singleLimit }.map(\.0)
            var out: [FlexDropResult] = []
            var fallbackNote: String?
            do {
                // ≤10 small files per request
                var batches: [[URL]] = []
                var i = 0
                while i < small.count { batches.append(Array(small[i..<min(i + 10, small.count)])); i += 10 }
                for b in batches {
                    do {
                        out += try await api.cloudUpload(b, options: opts, onBytes: bump)
                    } catch FlexDropAPI.APIError.needsVerification {
                        fallbackNote = "FlexDrop wanted a human check, so these were sent with the standard 7-day link (no expiry, burn or password options)."
                        for f in b { out.append(try await api.shortcutsUpload(f, onBytes: bump)) }
                    }
                }
                for f in large { out.append(try await api.chunkedUpload(f, options: opts, onBytes: bump)) }
                let results = out
                let noteText = fallbackNote
                await MainActor.run { self.finish(results, note: noteText) }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { self.fail(msg) }
            }
        }
    }

    private func finish(_ r: [FlexDropResult], note: String?) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
            results = r
            selectedPin = r.first?.pin
            phase = .done
        }
        self.note = note
        history = Array((r + history).prefix(20))
        saveHistory()
        DownloadWatcher.shared.kick()
        if r.count == 1, let first = r.first { copy(first.link, toast: "Link copied") }
        NSSound(named: "Glass")?.play()
    }

    private func fail(_ msg: String) {
        withAnimation { phase = .failed(msg) }
    }

    func retry() { upload() }

    func show(_ result: FlexDropResult) {
        results = [result]
        selectedPin = result.pin
        note = nil
        phase = .done
        showWindow()
    }

    func deleteUpload(_ r: FlexDropResult) {
        api.delete(pin: r.pin)
        history.removeAll { $0.pin == r.pin }
        saveHistory()
        results.removeAll { $0.pin == r.pin }
        if results.isEmpty { closeWindow() } else { selectedPin = results.first?.pin }
        HUD.shared.show("Deleted from FlexDrop", symbol: "trash.fill")
    }

    // MARK: Receiving

    func promptReceive() {
        guard let pin = Prompt.text("Receive from FlexDrop", message: "Enter the PIN someone gave you.",
                                    placeholder: "6-digit PIN", ok: "Receive") else { return }
        receive(pin: pin)
    }

    func receive(pin raw: String, password: String? = nil) {
        let pin = raw.filter(\.isNumber)
        guard (4...6).contains(pin.count) else { HUD.shared.show("A PIN has 4–6 digits", symbol: "number"); return }
        HUD.shared.show("Receiving \(pin)…", spinning: true)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        Task { [api] in
            do {
                switch try await api.meta(pin: pin, password: password) {
                case .notFound:
                    await MainActor.run { HUD.shared.show("No file for PIN \(pin): expired or already downloaded", symbol: "questionmark.circle.fill", duration: 3) }
                case .needsPassword:
                    await MainActor.run {
                        HUD.shared.hide()
                        if let pw = Prompt.text("Password needed", message: "PIN \(pin) is password-protected.",
                                                placeholder: "Password", ok: "Unlock", secure: true) {
                            self.receive(pin: pin, password: pw)
                        }
                    }
                case .single(let filename):
                    let url = try await api.download(pin, password: password, saveAs: filename, into: downloads)
                    await MainActor.run { self.received([url]) }
                case .batch(let items):
                    var urls: [URL] = []
                    for item in items {
                        urls.append(try await api.download("download/\(item.id)", password: nil, saveAs: item.filename, into: downloads))
                    }
                    let got = urls
                    await MainActor.run { self.received(got) }
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { HUD.shared.show(msg, symbol: "exclamationmark.triangle.fill", duration: 3) }
            }
        }
    }

    private func received(_ urls: [URL]) {
        ShelfStore.shared.add(urls: urls)
        HUD.shared.show("Received \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files") · saved to Downloads",
                        symbol: "arrow.down.circle.fill", duration: 2.5)
        NSSound(named: "Glass")?.play()
        ShelfController.shared.reveal()
    }

    // MARK: Utilities

    func copy(_ text: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        flash(toast)
    }

    func copyImage(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
        flash("QR code copied")
    }

    func flash(_ text: String) {
        toastWork?.cancel()
        withAnimation(.snappy) { toast = text }
        let w = DispatchWorkItem { [weak self] in withAnimation(.snappy) { self?.toast = nil } }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: w)
    }

    /// Called by DownloadWatcher.
    func update(pin: String, downloadedAt: Date? = nil, gone: Bool = false) {
        guard let i = history.firstIndex(where: { $0.pin == pin }) else { return }
        if let downloadedAt { history[i].downloadedAt = downloadedAt }
        if gone { history[i].gone = true }
        saveHistory()
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { UserDefaults.standard.set(d, forKey: "flexdropHistory") }
    }

    private func showWindow() {
        if window == nil {
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 580),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].forEach { w.standardWindowButton($0)?.isHidden = true }
            w.isMovableByWindowBackground = true
            w.level = .floating
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.backgroundColor = .clear
            w.isOpaque = false
            w.contentView = NSHostingView(rootView: FlexDropView(center: self))
            w.center()
            window = w
        }
        window?.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func closeWindow() {
        guard let w = window else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            w.animator().alphaValue = 0
        }, completionHandler: {
            w.orderOut(nil)
            w.alphaValue = 1
        })
    }
}

// MARK: - UI

struct FlexDropView: View {
    @ObservedObject var center: FlexDropCenter

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 14) {
                header
                content
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 20)

            if let toast = center.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .dGlass(16, tint: .green)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(width: 380)
        .frame(minHeight: 540)
        .dGlass(26)
    }

    @ViewBuilder private var content: some View {
        switch center.phase {
        case .idle: Spacer()
        case .options: FlexDropOptionsView(center: center)
        case .uploading(let p, let label): uploading(p, label)
        case .failed(let msg): failed(msg)
        case .done:
            if center.results.count > 1 { pinStrip }
            if let r = center.current { FlexDropResultView(result: r, center: center).id(r.pin) }
            if let note = center.note {
                Text(note).font(.system(size: 10.5)).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)))
            VStack(alignment: .leading, spacing: 0) {
                Text("FlexDrop").font(.system(size: 15, weight: .semibold))
                Text("drop.deweysworld.app").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { center.promptReceive() } label: {
                Image(systemName: "arrow.down.to.line").font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(CircleIconButtonStyle())
            .help("Receive by PIN")
            Button { center.closeWindow() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(CircleIconButtonStyle())
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
        }
    }

    private var pinStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(center.results) { r in
                    Button { withAnimation(.snappy) { center.selectedPin = r.pin } } label: {
                        HStack(spacing: 6) {
                            Text(r.pin).font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                            Text(r.fileName).lineLimit(1).frame(maxWidth: 90)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(center.current?.pin == r.pin ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func uploading(_ p: Double, _ label: String) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 20)
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 10)
                Circle().trim(from: 0, to: max(0.02, p))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: p)
                VStack(spacing: 2) {
                    Text("\(Int(p * 100))%").font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                    Text(p >= 0.98 ? "Finishing…" : "Uploading").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, height: 150)
            Text(label).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity)
    }

    private func failed(_ msg: String) -> some View {
        VStack(spacing: 14) {
            Spacer(minLength: 20)
            Image(systemName: "icloud.slash").font(.system(size: 44, weight: .light)).foregroundStyle(.orange)
            Text("Upload failed").font(.system(size: 16, weight: .semibold))
            Text(msg).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if msg.contains("Sign in") && !FlexAccount.shared.signedIn {
                Button { FlexAccount.shared.signIn() } label: {
                    Label("Sign in with Google", systemImage: "person.crop.circle.badge.plus")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Try Again") { center.retry() }.controlSize(.regular)
            } else {
                Button("Try Again") { center.retry() }.controlSize(.large).keyboardShortcut(.defaultAction)
            }
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity)
    }
}

struct FlexDropOptionsView: View {
    @ObservedObject var center: FlexDropCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Files
            VStack(alignment: .leading, spacing: 6) {
                ForEach(center.pending.prefix(4), id: \.self) { u in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 22, height: 22)
                        Text(u.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file))
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                if center.pending.count > 4 {
                    Text("+ \(center.pending.count - 4) more").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .dCard()

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Expires after").font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $center.optTTL) {
                        Text("1 hour").tag("1h")
                        Text("1 day").tag("1d")
                        Text("7 days").tag("7d")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }
                SettingToggle("Delete after first download", isOn: $center.optBurn)
                if center.pending.count > 1 {
                    SettingToggle("One PIN for all \(center.pending.count) files", isOn: $center.optOnePin)
                }
                HStack {
                    Text("Password").font(.system(size: 12.5))
                    Spacer()
                    SecureField("Optional · 4+ characters", text: $center.optPassword)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                }
            }
            .dCard()

            Spacer(minLength: 0)
            Button {
                center.upload()
            } label: {
                Label("Upload & Get PIN", systemImage: "paperplane.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            Text("Expiry and burn are remembered for next time.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }
}

struct FlexDropResultView: View {
    let result: FlexDropResult
    let center: FlexDropCenter

    private var qr: NSImage? { QR.image(for: result.link) }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("PIN").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(2)
                Button { center.copy(result.pin, toast: "PIN copied") } label: {
                    Text(spaced(result.pin))
                        .font(.system(size: 50, weight: .bold, design: .rounded).monospacedDigit())
                        .tracking(3)
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to copy PIN")
                Text(result.fileName).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }

            if let qr {
                Button { center.copyImage(qr) } label: {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .help("Click to copy QR image")
                .onDrag { NSItemProvider(object: qr) }
            }

            Button { center.copy(result.link, toast: "Link copied") } label: {
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.system(size: 11, weight: .semibold))
                    Text(result.link.replacingOccurrences(of: "https://", with: ""))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "doc.on.doc").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                ActionTile(symbol: "doc.on.doc", title: "Copy Link") { center.copy(result.link, toast: "Link copied") }
                ActionTile(symbol: "number", title: "Copy PIN") { center.copy(result.pin, toast: "PIN copied") }
                ShareLinkTile(link: result.link).frame(maxWidth: .infinity).frame(height: 54)
                ActionTile(symbol: "safari", title: "Open") {
                    if let u = URL(string: result.link) { NSWorkspace.shared.open(u) }
                }
            }

            HStack(spacing: 6) {
                if result.burn == true { Badge(text: "Burns after 1 download", symbol: "flame.fill", color: .orange) }
                if result.hasPassword == true { Badge(text: "Password", symbol: "lock.fill", color: .blue) }
                Text("Expires \(result.expiresAt, style: .relative)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button(role: .destructive) { center.deleteUpload(result) } label: {
                    Image(systemName: "trash").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .help("Delete upload")
            }
        }
    }

    private func spaced(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return String(pin.prefix(3)) + " " + String(pin.suffix(3))
    }
}

struct Badge: View {
    let text: String
    let symbol: String
    let color: Color
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

struct ActionTile: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                Text(title).font(.system(size: 10.5, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hover.on ? 0.12 : 0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
    }
}

/// Share tile backed by the native macOS share picker (Messages, AirDrop, Mail, LINE…).
struct ShareLinkTile: NSViewRepresentable {
    let link: String
    func makeNSView(context: Context) -> ShareLinkTileView { ShareLinkTileView() }
    func updateNSView(_ v: ShareLinkTileView, context: Context) { v.link = link }
}

final class ShareLinkTileView: NSView {
    var link = ""
    private let stack = NSStackView()
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")!
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))!)
        icon.contentTintColor = .labelColor
        let label = NSTextField(labelWithString: "Share")
        label.font = .systemFont(ofSize: 10.5, weight: .medium)
        stack.orientation = .vertical
        stack.spacing = 5
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 54) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(hovering ? 0.12 : 0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let url = URL(string: link) else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }
}


// MARK: - "Downloaded" alerts

/// Watches recent uploads and notifies the moment someone downloads one.
/// Checks often right after an upload, then less and less (battery- and server-friendly).
final class DownloadWatcher: NSObject, UNUserNotificationCenterDelegate {
    static let shared = DownloadWatcher()
    private let api = FlexDropAPI()
    private var timer: Timer?
    private var cursor = 0

    func start() {
        UNUserNotificationCenter.current().delegate = self
        kick()
    }

    private var pending: [FlexDropResult] {
        FlexDropCenter.shared.history.filter { $0.downloadedAt == nil && $0.gone != true && $0.expiresAt > Date() }
    }

    /// Re-plans the next check based on how fresh the newest pending upload is.
    func kick() {
        timer?.invalidate()
        let p = pending
        guard !p.isEmpty else { timer = nil; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let newest = p.map { Date().timeIntervalSince($0.date) }.min() ?? .infinity
        let interval: TimeInterval = newest < 600 ? 20 : newest < 3600 ? 60 : newest < 86400 ? 300 : 900
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.check() }
        t.tolerance = interval * 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func check() {
        let p = pending
        guard !p.isEmpty else { return }
        // At most 3 lookups per round, rotating through the list.
        let batch = (0..<min(3, p.count)).map { p[(cursor + $0) % p.count] }
        cursor += batch.count
        Task {
            for r in batch {
                let status = await api.downloadStatus(pin: r.pin)
                await MainActor.run { self.handle(r, status) }
            }
            await MainActor.run { self.kick() }
        }
    }

    private func handle(_ r: FlexDropResult, _ status: FlexDropAPI.DownloadStatus) {
        switch status {
        case .downloaded(let date):
            FlexDropCenter.shared.update(pin: r.pin, downloadedAt: date)
            notify(r, burned: false)
        case .gone:
            if r.burn == true && r.expiresAt > Date() {
                // Burn-after-read files disappear when someone downloads them.
                FlexDropCenter.shared.update(pin: r.pin, downloadedAt: Date())
                notify(r, burned: true)
            } else {
                FlexDropCenter.shared.update(pin: r.pin, gone: true)
            }
        case .waiting, .unknown:
            break
        }
    }

    private func notify(_ r: FlexDropResult, burned: Bool) {
        let c = UNMutableNotificationContent()
        c.title = "Downloaded: \(r.fileName)"
        c.body = burned ? "PIN \(r.pin) was opened and has now been deleted." : "Someone just opened PIN \(r.pin)."
        c.sound = .default
        c.userInfo = ["pin": r.pin]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "dl-\(r.pin)", content: c, trigger: nil))
        HUD.shared.show("\(r.fileName) was downloaded", symbol: "arrow.down.circle.fill", duration: 3)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let pin = response.notification.request.content.userInfo["pin"] as? String,
           let r = FlexDropCenter.shared.history.first(where: { $0.pin == pin }) {
            DispatchQueue.main.async { FlexDropCenter.shared.show(r) }
        }
        completionHandler()
    }
}
