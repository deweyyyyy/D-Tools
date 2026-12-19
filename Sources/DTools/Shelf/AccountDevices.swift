import AppKit
import Network
import FlexDropKit
import UserNotifications

/// "My devices": this Mac as a device in the user's FlexDrop account.
///
/// Implements the D-Tools side of flexlab-code/docs/ACCOUNT-DEVICES.md (section 6):
///  1. claim deviceOwners/<id> with the pairing-key proof, so only this account can read our queue
///  2. register userDevices/<uid>/<id> once, then 3. PATCH a heartbeat every 120 s (a missing entry = removed)
///  4. on sign-out / New Address delete the entry and the claim
///  5. read requestQueue/<id> with ?auth= (PhoneAnywhere), 6. keep the LAN receiver on,
///  7. list the account's other devices and send to them, 8. refresh /net-id.
/// Active only while signed in with Google AND Phone → Mac "Anywhere" is on.
@MainActor
final class AccountDevices: ObservableObject {
    static let shared = AccountDevices()

    struct LAN: Equatable { let port: Int; let token: String; let ips: [String] }

    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let app: String            // "web" | "dtools"
        let platform: String
        let lastSeen: Date?
        let netId: String?
        let peerId: String?
        let lan: LAN?

        var online: Bool {
            guard let lastSeen else { return false }
            return Date().timeIntervalSince(lastSeen) < (app == "dtools" ? 300 : 120)
        }

        var symbol: String {
            switch platform {
            case "ios", "android": return "iphone"
            case "mac": return app == "dtools" ? "laptopcomputer" : "safari"
            case "windows", "linux": return "pc"
            default: return "globe"
            }
        }
    }

    @Published private(set) var active = false
    @Published private(set) var devices: [Device] = []
    @Published private(set) var myName: String?
    @Published private(set) var problem: String?
    @Published private(set) var sendStatus: String?
    @Published private(set) var netId: String?

    static let firebase = URL(string: "https://deweytng-default-rtdb.firebaseio.com")!
    private static let site = URL(string: "https://drop.deweysworld.app")!

    private var starting = false
    private var beatTimer: Timer?
    private var netTimer: Timer?
    private var monitor: NWPathMonitor?
    private var pathGeneration = 0
    private var activeUid: String?
    private var activeId: String?

    private var wanted: Bool { FlexAccount.shared.signedIn && PhoneAnywhere.shared.enabled }

    // MARK: Lifecycle

    /// Call whenever sign-in or "Anywhere" changes, and at launch.
    func refresh() {
        if wanted {
            if !active && !starting { Task { await start() } }
        } else if active || starting {
            pause()
        }
    }

    private func start() async {
        starting = true
        defer { starting = false }
        problem = nil
        guard let token = await FlexAccount.shared.currentIdToken(), let uid = FlexAccount.shared.uid else {
            problem = "Couldn’t reach your FlexDrop account. D-Tools will try again."
            scheduleRetry()
            return
        }
        let anywhere = PhoneAnywhere.shared
        let id = anywhere.deviceId

        // 1. Claim the id. It has a pairing key, so prove it in the same write.
        _ = await anywhere.ensureKeyRegistered()
        guard await claim(id: id, uid: uid, key: anywhere.sendKey, token: token) else { return }

        // 6. LAN receiver stays on while we're in the account.
        PhoneDrop.shared.setKeepAlive(true)

        // 8. Same-network hint.
        await refreshNetId()

        // 2. Register once (remember it), afterwards only heartbeats so a rename on the site sticks.
        let flag = "accountDeviceRegistered-\(uid)-\(id)"
        if UserDefaults.standard.bool(forKey: flag) {
            guard await beat() else { return }
        } else {
            var entry: [String: Any] = ["name": String(anywhere.deviceName.prefix(64)), "app": "dtools", "platform": "mac",
                                        "lastSeen": [".sv": "timestamp"]]
            if let netId { entry["netId"] = netId }
            if let lan = lanJSON() { entry["lan"] = lan }
            let (status, _) = await fb("PUT", "userDevices/\(uid)/\(id)", body: entry, token: token)
            guard status == 200 else {
                problem = "FlexDrop didn’t accept this Mac (\(status)). D-Tools will try again."
                scheduleRetry()
                return
            }
            UserDefaults.standard.set(true, forKey: flag)
            await loadList()
        }

        activeUid = uid
        activeId = id
        active = true
        // 5. Re-open the queue stream with ?auth= now that the id is claimed.
        anywhere.reconnect()
        startTimers()
        lanChanged()            // the receiver may have come up after the first write
    }

    /// Stops heartbeats (Anywhere turned off). The entry stays and turns grey, as on quit.
    private func pause() {
        stopTimers()
        active = false
        devices = []
        PhoneDrop.shared.setKeepAlive(false)
    }

    /// 4. Sign-out or New Address: delete the entry and the claim (the claim must go,
    /// or this Mac can't read its own queue while signed out).
    func leave() async {
        stopTimers()
        let wasActive = active
        active = false
        devices = []
        myName = nil
        PhoneDrop.shared.setKeepAlive(false)
        guard let token = await FlexAccount.shared.currentIdToken(), let uid = FlexAccount.shared.uid else { return }
        let id = activeId ?? PhoneAnywhere.shared.deviceId
        _ = await fb("DELETE", "userDevices/\(uid)/\(id)", token: token)
        _ = await fb("DELETE", "deviceOwners/\(id)", token: token)
        UserDefaults.standard.removeObject(forKey: "accountDeviceRegistered-\(uid)-\(id)")
        activeId = nil; activeUid = nil
        if wasActive { PhoneAnywhere.shared.reconnect() }
    }

    private func scheduleRetry() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            AccountDevices.shared.refresh()
        }
    }

    // MARK: 1. Claim

    private func claim(id: String, uid: String, key: String, token: String) async -> Bool {
        let proof = "queueProofs/\(id)/claim"
        _ = await fb("DELETE", proof, token: token)                 // leftover from a failed try
        var (status, _) = await fb("PATCH", "", body: ["deviceOwners/\(id)": uid, proof: key], token: token)
        _ = await fb("DELETE", proof, token: token)
        if status != 200 {
            // No key registered for this id (older install): a plain claim is allowed then.
            (status, _) = await fb("PATCH", "", body: ["deviceOwners/\(id)": uid], token: token)
        }
        if status == 200 { return true }
        if status == 401 || status == 403 {
            problem = "Another FlexDrop account already owns this Mac’s address. Use New Address below to start fresh."
        } else {
            problem = "Couldn’t reach FlexDrop (\(status)). D-Tools will try again."
            scheduleRetry()
        }
        return false
    }

    // MARK: 3. Heartbeat

    private func startTimers() {
        stopTimers()
        let b = Timer(timeInterval: 120, repeats: true) { _ in Task { @MainActor in _ = await AccountDevices.shared.beat() } }
        b.tolerance = 20
        RunLoop.main.add(b, forMode: .common)
        beatTimer = b
        let n = Timer(timeInterval: 30 * 60, repeats: true) { _ in
            Task { @MainActor in await AccountDevices.shared.refreshNetId(); _ = await AccountDevices.shared.beat() }
        }
        n.tolerance = 60
        RunLoop.main.add(n, forMode: .common)
        netTimer = n
        watchNetwork()
    }

    private func stopTimers() {
        beatTimer?.invalidate(); beatTimer = nil
        netTimer?.invalidate(); netTimer = nil
        monitor?.cancel(); monitor = nil
    }

    /// PATCH {lastSeen, netId, lan}. Returns false if the device was removed (then signs out).
    @discardableResult
    func beat() async -> Bool {
        guard let token = await FlexAccount.shared.currentIdToken(), let uid = FlexAccount.shared.uid else { return true }
        let id = PhoneAnywhere.shared.deviceId
        var patch: [String: Any] = ["lastSeen": [".sv": "timestamp"]]
        if let netId { patch["netId"] = netId }
        if let lan = lanJSON() { patch["lan"] = lan }
        let (status, _) = await fb("PATCH", "userDevices/\(uid)/\(id)", body: patch, token: token)
        if status != 200 {
            let (s2, value) = await fb("GET", "userDevices/\(uid)/\(id)", token: token)
            if s2 == 200 && (value == nil || value is NSNull) {
                removedRemotely()
                return false
            }
        }
        await loadList()
        return true
    }

    /// Removed (or "Sign out on all devices") from another device: sign out. Never PUT it back.
    private func removedRemotely() {
        stopTimers()
        active = false
        devices = []
        UserDefaults.standard.removeObject(forKey: "accountDeviceRegistered-\(FlexAccount.shared.uid ?? "")-\(PhoneAnywhere.shared.deviceId)")
        HUD.shared.show("This Mac was removed from your FlexDrop account", symbol: "person.crop.circle.badge.minus", duration: 3)
        FlexAccount.shared.signOut()
    }

    /// 7. The account's devices (others) and this Mac's name as set on the site.
    func loadList() async {
        guard let token = await FlexAccount.shared.currentIdToken(), let uid = FlexAccount.shared.uid else { return }
        let (status, value) = await fb("GET", "userDevices/\(uid)", token: token)
        guard status == 200 else { return }
        let all = value as? [String: Any] ?? [:]
        let me = PhoneAnywhere.shared.deviceId
        var list: [Device] = []
        for (id, raw) in all {
            guard id.range(of: "^[0-9]{8}$", options: .regularExpression) != nil, let v = raw as? [String: Any],
                  let name = v["name"] as? String else { continue }
            if id == me { myName = name; continue }
            var lan: LAN?
            if let l = v["lan"] as? [String: Any], let port = l["port"] as? Int, let tok = l["token"] as? String {
                let ips = (l["ips"] as? [Any] ?? (l["ips"] as? [String: Any]).map { Array($0.values) } ?? [])
                    .compactMap { $0 as? String }.filter(PhoneDrop.isPrivateIPv4)
                if !ips.isEmpty { lan = LAN(port: port, token: tok, ips: ips) }
            }
            list.append(Device(id: id, name: name, app: v["app"] as? String ?? "web", platform: v["platform"] as? String ?? "other",
                               lastSeen: (v["lastSeen"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
                               netId: v["netId"] as? String, peerId: v["peerId"] as? String, lan: lan))
        }
        devices = list.sorted {
            if $0.online != $1.online { return $0.online }
            return ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast)
        }
    }

    func sameWiFi(_ d: Device) -> Bool { netId != nil && d.netId == netId }

    // MARK: 6. LAN receiver details for the entry

    private func lanJSON() -> [String: Any]? {
        let drop = PhoneDrop.shared
        guard drop.keepAlive, let port = drop.port else { return nil }
        let ips = PhoneDrop.localIPv4s()
        guard !ips.isEmpty else { return nil }
        return ["port": Int(port), "token": drop.accountToken, "ips": ips]
    }

    /// The receiver came up (or moved to another port): tell the account soon.
    func lanChanged() {
        guard active else { return }
        Task { _ = await beat() }
    }

    // MARK: 8. /net-id

    func refreshNetId() async {
        var req = URLRequest(url: Self.site.appendingPathComponent("net-id"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        netId = (j["netId"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(32)) }
    }

    private func watchNetwork() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in AccountDevices.shared.networkChanged() }
        }
        m.start(queue: DispatchQueue(label: "dtools.account.path"))
        monitor = m
    }

    private func networkChanged() {
        pathGeneration += 1
        let gen = pathGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)        // let the network settle
            guard gen == self.pathGeneration, self.active else { return }
            PhoneDrop.shared.setKeepAlive(true)      // restarts the receiver if it couldn't start offline
            await self.refreshNetId()
            _ = await self.beat()
        }
    }

    // MARK: 7. Sending to my devices

    func send(_ urls: [URL], to d: Device) {
        guard !urls.isEmpty else { return }
        Task { await sendNow(urls, to: d) }
    }

    private func sendNow(_ input: [URL], to d: Device) async {
        let files = await prepare(input)
        guard !files.isEmpty else { return }
        let label = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
        var remaining = files

        // D-Tools → D-Tools on the same Wi-Fi: straight to the other Mac's receiver.
        if d.app == "dtools", sameWiFi(d), let lan = d.lan {
            status("Sending \(label) to \(d.name) over Wi-Fi…")
            remaining = await sendLAN(files, lan: lan)
            if remaining.isEmpty {
                done("Sent over Wi-Fi to \(d.name)", symbol: "wifi")
                return
            }
        }

        // Everyone else (and anything the LAN send couldn't finish): FlexDrop relay.
        guard let token = await FlexAccount.shared.currentIdToken() else {
            fail("Sign in to FlexDrop again to send to your devices.")
            return
        }
        let total = max(1, remaining.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
        let tooBig = remaining.first { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > FlexDropAPI.signedInLimit }
        if let tooBig { fail("“\(tooBig.lastPathComponent)” is over 500 MB, the FlexDrop limit."); return }
        var sent: Int64 = 0
        status("Sending \(label) to \(d.name)…")
        let api = FlexDropAPI()
        let me = PhoneAnywhere.shared
        do {
            let items = try await api.deviceUpload(remaining, senderName: myName ?? me.deviceName, senderId: me.deviceId,
                                                   targetIds: [d.peerId ?? d.id]) { n in
                sent += n
                let p = Int(min(99, Double(sent) / Double(total) * 100))
                Task { @MainActor in AccountDevices.shared.status("Sending \(label) to \(d.name)… \(p)%") }
            }
            for it in items {
                var entry: [String: Any] = ["fileId": it.fileId, "filename": String(it.filename.prefix(512)),
                                            "sender": String((myName ?? me.deviceName).prefix(64)), "senderId": me.deviceId,
                                            "isText": it.isText]
                if it.isBatch { entry["isBatch"] = true }
                let (s, _) = await fb("POST", "requestQueue/\(d.id)", body: entry, token: token)
                guard s == 200 else { throw FlexDropAPI.APIError.message("\(d.name) is no longer in your account.") }
            }
            done(remaining.count < files.count ? "Sent to \(d.name) (part over Wi-Fi)" : "Sent to \(d.name)", symbol: "paperplane.fill")
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Folders go as a ZIP.
    private func prepare(_ urls: [URL]) async -> [URL] {
        var out: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue { out.append(u); continue }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dtools-send-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let zip = dir.appendingPathComponent(u.lastPathComponent + ".zip")
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", u.path, zip.path]
                    do { try p.run(); p.waitUntilExit(); c.resume(returning: p.terminationStatus == 0) } catch { c.resume(returning: false) }
                }
            }
            if ok { out.append(zip) }
        }
        return out
    }

    /// Returns the files that did NOT make it (to be sent through the relay).
    private func sendLAN(_ files: [URL], lan: LAN) async -> [URL] {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5          // gives up fast if the other Mac isn't reachable
        cfg.waitsForConnectivity = false
        let s = URLSession(configuration: cfg)
        defer { s.finishTasksAndInvalidate() }
        let sender = (myName ?? PhoneAnywhere.shared.deviceName).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Mac"
        for ip in lan.ips {
            guard PhoneDrop.isPrivateIPv4(ip), let base = URL(string: "http://\(ip):\(lan.port)/\(lan.token)") else { continue }
            var left = files
            while let f = left.first {
                var req = URLRequest(url: base.appendingPathComponent("upload"))
                req.httpMethod = "POST"
                req.setValue(f.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-Filename")
                req.setValue(sender, forHTTPHeaderField: "X-Sender")
                guard let (_, r) = try? await s.upload(for: req, fromFile: f), (r as? HTTPURLResponse)?.statusCode == 200 else { break }
                left.removeFirst()
            }
            if left.count < files.count || left.isEmpty { return left }   // this address worked (at least partly)
        }
        return files
    }

    private func status(_ s: String) {
        sendStatus = s
        HUD.shared.show(s, spinning: true)
    }

    private func done(_ s: String, symbol: String) {
        sendStatus = nil
        HUD.shared.show(s, symbol: symbol, duration: 2.5)
        NSSound(named: "Glass")?.play()
    }

    private func fail(_ s: String) {
        sendStatus = nil
        HUD.shared.show(s, symbol: "exclamationmark.triangle.fill", duration: 3.5)
    }

    func pickAndSend(to d: Device) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.prompt = "Send"
        p.message = "Send to \(d.name)"
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { send(p.urls, to: d) }
    }

    // MARK: Firebase REST

    /// `path` without ".json"; "" is the database root. Returns (HTTP status, decoded JSON).
    func fb(_ method: String, _ path: String, body: Any? = nil, token: String?) async -> (Int, Any?) {
        var c = URLComponents(url: Self.firebase.appendingPathComponent(path.isEmpty ? ".json" : "\(path).json"),
                              resolvingAgainstBaseURL: false)!
        if let token { c.queryItems = [.init(name: "auth", value: token)] }
        var req = URLRequest(url: c.url!)
        req.httpMethod = method
        req.timeoutInterval = 20
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
        }
        guard let (d, r) = try? await URLSession.shared.data(for: req) else { return (0, nil) }
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        return (status, try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed))
    }
}
