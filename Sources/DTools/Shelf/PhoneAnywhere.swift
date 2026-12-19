import AppKit
import UserNotifications

/// Phone → Mac from anywhere, through FlexDrop.
///
/// D-Tools acts as a private FlexDrop device: the QR code opens
/// drop.deweysworld.app/?send_to=<id>, the phone uploads with FlexDrop's normal "Send to device",
/// and the Mac hears about it instantly over one quiet Firebase stream (requestQueue/<id>),
/// downloads the file, clears the queue entry and sends the phone a read receipt.
/// The Mac does not advertise itself in FlexDrop's public device list.
final class PhoneAnywhere: NSObject, ObservableObject, URLSessionDataDelegate {
    static let shared = PhoneAnywhere()

    static let firebase = URL(string: "https://deweytng-default-rtdb.firebaseio.com")!
    static let site = URL(string: "https://drop.deweysworld.app")!

    @Published private(set) var connected = false
    @Published private(set) var received = 0
    @Published private(set) var enabled: Bool
    @Published private(set) var problem: String?

    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var lineBuffer = ""
    private var processing = Set<String>()
    private var retryDelay: TimeInterval = 2
    private var fetchWork: DispatchWorkItem?
    private var connecting = false
    private var tokenRefresh: DispatchWorkItem?

    var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: "phoneAnywhereId") { return id }
        let id = String(Int.random(in: 10_000_000...99_999_999))
        UserDefaults.standard.set(id, forKey: "phoneAnywhereId")
        return id
    }

    /// Pairing secret. Lives only in the QR link's #fragment (never sent to servers in URLs/logs).
    /// Once FlexDrop's rules enforce it (see docs/D-TOOLS-INTEGRATION.md in flexlab-code), only
    /// phones that scanned this Mac's QR can queue files for it.
    var sendKey: String {
        if let k = UserDefaults.standard.string(forKey: "phoneAnywhereKey") { return k }
        let chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
        let k = String((0..<24).map { _ in chars.randomElement()! })
        UserDefaults.standard.set(k, forKey: "phoneAnywhereKey")
        return k
    }

    var deviceName: String {
        let n = (Host.current().localizedName ?? "Mac").replacingOccurrences(of: "’s", with: "'s")
        return String("\(n) · D-Tools".prefix(60))
    }

    /// The link inside the QR code: opens FlexDrop's "Send to <this Mac>" sheet.
    var link: URL {
        var c = URLComponents(url: Self.site, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "send_to", value: deviceId), .init(name: "name", value: deviceName),
                        .init(name: "app", value: "dtools")]
        c.fragment = "k=\(sendKey)"
        return c.url!
    }

    override init() {
        enabled = UserDefaults.standard.bool(forKey: "phoneAnywhereEnabled")
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120        // Firebase sends keep-alives every ~30 s
        cfg.timeoutIntervalForResource = 24 * 3600
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func startIfEnabled() { if enabled { connect() } }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "phoneAnywhereEnabled")
        if on {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            connect()
        } else {
            disconnect()
        }
        Task { @MainActor in AccountDevices.shared.refresh() }
    }

    /// New private address: old QR codes and bookmarks stop working.
    func newAddress() {
        Task { @MainActor in
            // Leave the account with the old id first (entry + claim), then start fresh.
            await AccountDevices.shared.leave()
            if self.enabled { self.disconnect() }
            self.clearPresence()
            UserDefaults.standard.removeObject(forKey: "phoneAnywhereId")
            UserDefaults.standard.removeObject(forKey: "phoneAnywhereKey")
            PhoneDrop.shared.rotateAccountToken()
            self.problem = nil
            self.objectWillChange.send()
            if self.enabled { self.connect() }
            AccountDevices.shared.refresh()
        }
    }

    /// Re-open the stream (e.g. with a fresh sign-in token).
    func reconnect() {
        guard enabled else { return }
        retryDelay = 1
        if let task { task.cancel() } else { connect() }
    }

    /// Adds ?auth=<idToken> when signed in: once this Mac's id is claimed by the account,
    /// only that account may read its queue.
    private func authed(_ path: String) async -> URL {
        var c = URLComponents(url: Self.firebase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if FlexAccount.shared.signedIn, let t = await FlexAccount.shared.currentIdToken() {
            c.queryItems = [.init(name: "auth", value: t)]
        }
        return c.url!
    }

    // MARK: Stream

    private func connect() {
        guard task == nil, !connecting else { return }
        connecting = true
        Task { @MainActor in
            let url = await self.authed("requestQueue/\(self.deviceId).json")
            self.connecting = false
            guard self.enabled, self.task == nil else { return }
            var req = URLRequest(url: url)
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            self.lineBuffer = ""
            let t = self.session.dataTask(with: req)
            self.task = t
            t.resume()
        }
    }

    private func disconnect() {
        tokenRefresh?.cancel()
        task?.cancel()
        task = nil
        connected = false
        heartbeat?.invalidate()
        heartbeat = nil
        clearPresence()
    }

    // MARK: Presence & pairing key (works once FlexDrop's rules include these paths)

    private var heartbeat: Timer?

    /// privatePeers/<id> = { name, app, lastSeen } — readable only by someone who knows the id,
    /// never listed publicly. FlexDrop shows the Mac as Online if lastSeen is under 5 minutes old.
    private func beat() {
        var req = URLRequest(url: Self.firebase.appendingPathComponent("privatePeers/\(deviceId).json"))
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "name": deviceName, "app": "dtools", "lastSeen": [".sv": "timestamp"]
        ])
        URLSession.shared.dataTask(with: req).resume()
    }

    private func startHeartbeat() {
        registerKey()
        beat()
        heartbeat?.invalidate()
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in self?.beat() }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        heartbeat = t
    }

    func clearPresence() {
        var req = URLRequest(url: Self.firebase.appendingPathComponent("privatePeers/\(deviceId).json"))
        req.httpMethod = "DELETE"
        URLSession.shared.dataTask(with: req).resume()
    }

    /// Awaitable key registration (needed before claiming the id for the account).
    func ensureKeyRegistered() async -> Bool {
        let id = deviceId
        if UserDefaults.standard.bool(forKey: "phoneAnywhereKeyRegistered-\(id)") { return true }
        var req = URLRequest(url: Self.firebase.appendingPathComponent("deviceKeys/\(id).json"))
        req.httpMethod = "PUT"
        req.httpBody = try? JSONSerialization.data(withJSONObject: sendKey, options: .fragmentsAllowed)
        guard let (_, r) = try? await URLSession.shared.data(for: req) else { return false }
        let ok = (r as? HTTPURLResponse)?.statusCode == 200
        if ok { UserDefaults.standard.set(true, forKey: "phoneAnywhereKeyRegistered-\(id)") }
        return ok
    }

    /// deviceKeys/<id> = sendKey (write-once, unreadable). Denied until the new rules are deployed; retried each connect.
    private func registerKey() {
        guard !UserDefaults.standard.bool(forKey: "phoneAnywhereKeyRegistered-\(deviceId)") else { return }
        var req = URLRequest(url: Self.firebase.appendingPathComponent("deviceKeys/\(deviceId).json"))
        req.httpMethod = "PUT"
        req.httpBody = try? JSONSerialization.data(withJSONObject: sendKey, options: .fragmentsAllowed)
        let id = deviceId
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            if (resp as? HTTPURLResponse)?.statusCode == 200 {
                UserDefaults.standard.set(true, forKey: "phoneAnywhereKeyRegistered-\(id)")
            }
        }.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let ok = status == 200
        connected = ok
        if ok {
            retryDelay = 2
            problem = nil
            startHeartbeat()
            // ID tokens last an hour: reconnect with a fresh one before it runs out.
            tokenRefresh?.cancel()
            if FlexAccount.shared.signedIn {
                let w = DispatchWorkItem { [weak self] in self?.reconnect() }
                tokenRefresh = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 50 * 60, execute: w)
            }
        } else if status == 401 && !FlexAccount.shared.signedIn {
            problem = "This Mac’s address belongs to a FlexDrop account. Sign in again (Settings) or use New Address."
        }
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lineBuffer += String(decoding: data, as: UTF8.self)
        while let r = lineBuffer.range(of: "\n") {
            let line = String(lineBuffer[..<r.lowerBound])
            lineBuffer.removeSubrange(..<r.upperBound)
            // Any put/patch means the queue changed; re-read it (simple and robust).
            if line.hasPrefix("event: put") || line.hasPrefix("event: patch") { scheduleFetch() }
            if line.hasPrefix("event: cancel") || line.hasPrefix("event: auth_revoked") { dataTask.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        self.task = nil
        connected = false
        guard enabled else { return }
        // Reconnect with gentle back-off (network changes, sleep/wake…).
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 300)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.enabled else { return }
            self.connect()
        }
    }

    private func scheduleFetch() {
        fetchWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.fetchQueue() }
        fetchWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    // MARK: Queue handling

    private func fetchQueue() {
        Task { @MainActor in
            let url = await self.authed("requestQueue/\(self.deviceId).json")
            self.fetchQueue(url)
        }
    }

    private func fetchQueue(_ url: URL) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self, let data,
                  let items = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return }
            DispatchQueue.main.async {
                for (key, item) in items.sorted(by: { $0.key < $1.key }) where !self.processing.contains(key) {
                    self.processing.insert(key)
                    Task { await self.handle(key: key, item: item) }
                }
            }
        }.resume()
    }

    private func handle(key: String, item: [String: Any]) async {
        guard let fileId = item["fileId"] as? String else { await clear(key); return }
        // Defence in depth: if a pairing key is present it must match ours.
        if let k = item["key"] as? String, k != sendKey { await clear(key); await MainActor.run { _ = self.processing.remove(key) }; return }
        let isText = item["isText"] as? Bool ?? false
        let isBatch = item["isBatch"] as? Bool ?? false
        let filename = item["filename"] as? String ?? "From phone"
        let sender = item["sender"] as? String ?? "Phone"
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var saved: [URL] = []
        var text: String?

        do {
            if isText {
                let (d, r) = try await URLSession.shared.data(from: Self.download(fileId, device: deviceId))
                guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.fileDoesNotExist) }
                let s = String(decoding: d, as: UTF8.self)
                let title = s.split(whereSeparator: \.isNewline).first.map { String($0.prefix(30)) } ?? "Text"
                let dest = PhoneDrop.shared.uniqueDestination(title.replacingOccurrences(of: "/", with: "-") + ".txt")
                try s.write(to: dest, atomically: true, encoding: .utf8)
                saved = [dest]
                text = s
            } else if isBatch {
                let (d, _) = try await URLSession.shared.data(from: Self.site.appendingPathComponent("meta/\(fileId)"))
                let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
                for f in (j?["items"] as? [[String: Any]] ?? []) {
                    guard let id = f["id"] as? String else { continue }
                    saved.append(try await save(id, name: f["filename"] as? String ?? "file", into: downloads))
                }
            } else {
                saved = [try await save(fileId, name: filename, into: downloads)]
            }
        } catch {
            // Expired or already gone: just clear it from the queue.
        }

        await clear(key)
        if let senderId = item["senderId"] as? String, !saved.isEmpty { receipt(to: senderId, filename: filename, fileId: fileId) }
        let files = saved, t = text
        await MainActor.run {
            self.processing.remove(key)
            guard !files.isEmpty else { return }
            self.received += files.count
            if let t {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(t, forType: .string)
            }
            ShelfStore.shared.add(urls: files)
            ShelfController.shared.reveal()
            NSSound(named: "Glass")?.play()
            let c = UNMutableNotificationContent()
            c.title = "From \(sender)"
            c.body = files.count == 1 ? (t != nil ? "Text copied to your clipboard." : files[0].lastPathComponent) : "\(files.count) files"
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "phone-\(key)", content: c, trigger: nil))
        }
    }

    private static func download(_ fileId: String, device: String) -> URL {
        var c = URLComponents(url: site.appendingPathComponent("download/\(fileId)"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "device", value: device)]
        return c.url!
    }

    private func save(_ fileId: String, name: String, into dir: URL) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(from: Self.download(fileId, device: deviceId))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.fileDoesNotExist) }
        let dest = PhoneDrop.shared.uniqueDestination(name)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    private func clear(_ key: String) async {
        var req = URLRequest(url: await authed("requestQueue/\(deviceId)/\(key).json"))
        req.httpMethod = "DELETE"
        _ = try? await URLSession.shared.data(for: req)
    }

    /// Lets the phone's FlexDrop page show "downloaded by <this Mac>".
    private func receipt(to senderId: String, filename: String, fileId: String) {
        guard senderId.range(of: "^[A-Za-z0-9_-]{1,32}$", options: .regularExpression) != nil else { return }
        var req = URLRequest(url: Self.firebase.appendingPathComponent("readReceipts/\(senderId).json"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "filename": String(filename.prefix(500)), "fileId": String(fileId.prefix(128)),
            "by": String(deviceName.prefix(64)), "downloadedAt": Int(Date().timeIntervalSince1970 * 1000)
        ])
        URLSession.shared.dataTask(with: req).resume()
    }
}
