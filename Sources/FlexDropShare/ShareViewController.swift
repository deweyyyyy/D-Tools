import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FlexDropKit

/// "FlexDrop" in the macOS Share menu (Finder, Safari, Photos, Preview…).
/// Uploads right inside the share sheet and shows a big PIN + QR code.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private let model = ShareModel()

    override func loadView() {
        let host = NSHostingView(rootView: ShareView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 500)
        view = host
        preferredContentSize = NSSize(width: 360, height: 500)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.done = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil) }
        model.cancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        model.load(items.flatMap { $0.attachments ?? [] })
    }
}

final class ShareModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, uploading(Double), done, failed(String) }

    @Published var phase: Phase = .loading
    @Published var files: [URL] = []
    @Published var text: String?
    @Published var ttl = "7d"
    @Published var burn = false
    @Published var onePin = true
    @Published var results: [FlexDropResult] = []
    @Published var selected = 0
    @Published var toast: String?

    var done: () -> Void = {}
    var cancel: () -> Void = {}
    private let api = FlexDropAPI()

    func load(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        var urls: [URL] = []
        var texts: [String] = []
        let lock = NSLock()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        for p in providers {
            group.enter()
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    defer { group.leave() }
                    var u: URL?
                    if let d = item as? Data { u = URL(dataRepresentation: d, relativeTo: nil) }
                    else if let x = item as? URL { u = x }
                    if let u { lock.lock(); urls.append(u); lock.unlock() }
                }
            } else if let type = [UTType.image, .movie, .pdf, .data].first(where: { p.hasItemConformingToTypeIdentifier($0.identifier) }),
                      type != .data || !p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                // Photos, Preview, etc. hand over data: copy it into our container first.
                p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }
                    let dest = tmp.appendingPathComponent(p.suggestedName.map { $0 + "." + url.pathExtension } ?? url.lastPathComponent)
                    try? FileManager.default.copyItem(at: url, to: dest)
                    lock.lock(); urls.append(dest); lock.unlock()
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                p.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                    defer { group.leave() }
                    let s = (item as? URL)?.absoluteString ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil)?.absoluteString }
                    if let s { lock.lock(); texts.append(s); lock.unlock() }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                p.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                    defer { group.leave() }
                    if let s = item as? String { lock.lock(); texts.append(s); lock.unlock() }
                }
            } else {
                group.leave()
            }
        }
        group.notify(queue: .main) {
            self.files = urls
            self.text = texts.isEmpty ? nil : texts.joined(separator: "\n")
            self.phase = (urls.isEmpty && self.text == nil) ? .failed("Nothing to share here.") : .ready
        }
    }

    func upload() {
        let opts = FlexDropOptions(ttl: ttl, burn: burn, password: "", onePin: onePin)
        let files = self.files, text = self.text
        let sizes = files.map { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let total = max(1, sizes.reduce(0, +))
        phase = .uploading(0)
        Task {
            var sent: Int64 = 0
            let bump: (Int64) -> Void = { n in
                sent += n
                let p = min(0.99, Double(sent) / Double(total))
                DispatchQueue.main.async { self.phase = .uploading(p) }
            }
            do {
                var out: [FlexDropResult] = []
                let small = zip(files, sizes).filter { $0.1 <= FlexDropAPI.singleLimit }.map(\.0)
                let large = zip(files, sizes).filter { $0.1 > FlexDropAPI.singleLimit }.map(\.0)
                var i = 0
                while i < small.count {
                    let batch = Array(small[i..<min(i + 10, small.count)])
                    do { out += try await api.cloudUpload(batch, options: opts, onBytes: bump) }
                    catch FlexDropAPI.APIError.needsVerification {
                        for f in batch { out.append(try await api.shortcutsUpload(f, onBytes: bump)) }
                    }
                    i += 10
                }
                for f in large { out.append(try await api.chunkedUpload(f, options: opts, onBytes: bump)) }
                if let text, files.isEmpty { out.append(try await api.uploadText(text, options: opts)) }
                let results = out
                await MainActor.run {
                    self.results = results
                    self.selected = 0
                    self.phase = .done
                    if results.count == 1 { self.copy(results[0].link, "Link copied") }
                    NSSound(named: "Glass")?.play()
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { self.phase = .failed(msg) }
            }
        }
    }

    func copy(_ s: String, _ toast: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        withAnimation(.snappy) { self.toast = toast }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation(.snappy) { self.toast = nil } }
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("FlexDrop").font(.system(size: 15, weight: .semibold))
                        Text("drop.deweysworld.app").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                content
            }
            .padding(20)
            if let t = model.toast {
                Label(t, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(.regularMaterial))
                    .padding(.top, 8)
            }
        }
        .frame(width: 360, height: 500)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            Spacer(); ProgressView(); Spacer()
        case .ready:
            ready
        case .uploading(let p):
            Spacer()
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 10)
                Circle().trim(from: 0, to: max(0.02, p))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(p * 100))%").font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
            }
            .frame(width: 140, height: 140)
            Spacer()
        case .done:
            done
        case .failed(let msg):
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 36)).foregroundStyle(.orange)
            Text(msg).font(.system(size: 12)).multilineTextAlignment(.center)
            Spacer()
            HStack {
                Button("Close") { model.cancel() }
                if !model.files.isEmpty || model.text != nil { Button("Try Again") { model.upload() }.keyboardShortcut(.defaultAction) }
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.files.prefix(4), id: \.self) { u in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 22, height: 22)
                        Text(u.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    }
                }
                if model.files.count > 4 { Text("+ \(model.files.count - 4) more").font(.system(size: 11)).foregroundStyle(.secondary) }
                if model.files.isEmpty, let t = model.text {
                    Text(t).font(.system(size: 12)).lineLimit(3)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))

            VStack(alignment: .leading, spacing: 10) {
                Picker("Expires", selection: $model.ttl) {
                    Text("1 hour").tag("1h"); Text("1 day").tag("1d"); Text("7 days").tag("7d")
                }
                .pickerStyle(.segmented)
                Toggle("Delete after first download", isOn: $model.burn).toggleStyle(.switch).controlSize(.small)
                if model.files.count > 1 {
                    Toggle("One PIN for all \(model.files.count) files", isOn: $model.onePin).toggleStyle(.switch).controlSize(.small)
                }
            }
            .font(.system(size: 12.5))
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))

            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    model.upload()
                } label: {
                    Label("Upload & Get PIN", systemImage: "paperplane.fill").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var done: some View {
        let r = model.results[min(model.selected, model.results.count - 1)]
        return VStack(spacing: 12) {
            if model.results.count > 1 {
                Picker("", selection: $model.selected) {
                    ForEach(model.results.indices, id: \.self) { i in Text(model.results[i].pin).tag(i) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Text("PIN").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(2)
            Button { model.copy(r.pin, "PIN copied") } label: {
                Text(r.pin.count == 6 ? String(r.pin.prefix(3)) + " " + String(r.pin.suffix(3)) : r.pin)
                    .font(.system(size: 46, weight: .bold, design: .rounded).monospacedDigit())
                    .tracking(3)
            }
            .buttonStyle(.plain)
            if let qr = QR.image(for: r.link) {
                Image(nsImage: qr).interpolation(.none).resizable()
                    .frame(width: 160, height: 160).padding(10)
                    .background(RoundedRectangle(cornerRadius: 16).fill(.white))
            }
            Text(r.link.replacingOccurrences(of: "https://", with: ""))
                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack {
                Button("Copy Link") { model.copy(r.link, "Link copied") }
                Button("Copy PIN") { model.copy(r.pin, "PIN copied") }
                Spacer()
                Button("Done") { model.done() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }
}
