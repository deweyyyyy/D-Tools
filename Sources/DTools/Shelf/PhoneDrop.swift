import AppKit
import Network
import Darwin

/// Phone → Mac over your Wi-Fi: scan a QR code, pick photos, they land in Downloads and on the shelf.
/// A tiny web server runs only while you use it and stops after 15 idle minutes.
final class PhoneDrop: ObservableObject {
    static let shared = PhoneDrop()

    @Published private(set) var running = false
    @Published private(set) var address: URL?
    @Published private(set) var received = 0
    @Published private(set) var problem: String?
    /// "lan" (same Wi-Fi, direct) or "anywhere" (through FlexDrop).
    @Published var mode: String = UserDefaults.standard.string(forKey: "phoneMode") ?? "lan" {
        didSet { UserDefaults.standard.set(mode, forKey: "phoneMode") }
    }

    private var listener: NWListener?
    private var token = ""
    private var idle: DispatchWorkItem?
    /// While this Mac is in a FlexDrop account, the receiver stays on (no idle stop) with a stable
    /// token, so the account's other devices can send to it directly on the same Wi-Fi.
    @Published private(set) var keepAlive = false
    private(set) var port: UInt16?

    /// Stable token for account sends (8–64 of A-Z a-z 0-9 _ -). Rotates with "New Address".
    var accountToken: String {
        if let t = UserDefaults.standard.string(forKey: "lanAccountToken"), t.count >= 8 { return t }
        let t = String((0..<24).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789".randomElement()! })
        UserDefaults.standard.set(t, forKey: "lanAccountToken")
        return t
    }

    func rotateAccountToken() {
        UserDefaults.standard.removeObject(forKey: "lanAccountToken")
        if keepAlive { stop(force: true); setKeepAlive(true) }
    }

    /// Account mode on/off (called by AccountDevices).
    func setKeepAlive(_ on: Bool) {
        if on {
            keepAlive = true
            idle?.cancel()
            if listener != nil && token != accountToken { stop(force: true) }
            if listener == nil { start() }
        } else if keepAlive {
            keepAlive = false
            stop(force: true)
        }
    }
    let queue = DispatchQueue(label: "dtools.phonedrop")
    var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    static let preferredPort: UInt16 = 41842

    func toggle() { running ? stop() : start() }

    /// Private IPv4 addresses of this Mac (Wi-Fi first), for the account entry.
    static func localIPv4s() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var out: [String] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            guard isPrivateIPv4(ip) else { continue }
            if String(cString: ifa.ifa_name) == "en0" { out.insert(ip, at: 0) } else { out.append(ip) }
        }
        return Array(out.prefix(4))
    }

    static func isPrivateIPv4(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p.allSatisfy({ (0...255).contains($0) }) else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }

    func start() {
        guard listener == nil else { return }
        guard let ip = Self.localIPv4() else {
            problem = "Connect your Mac to Wi-Fi first."
            return
        }
        problem = nil
        token = keepAlive ? accountToken : String((0..<8).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
        received = 0
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l: NWListener
        // 41842: an unassigned port that common dev tools don't use
        // (avoids 3000/5173/8000/8080, Wrangler's 8787, AirPlay's 5000/7000, LocalSend's 53317).
        // If something else has it, macOS picks a free port instead.
        do { l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.preferredPort) ?? .any) }
        catch {
            do { l = try NWListener(using: params) } catch { problem = "Couldn’t start: \(error.localizedDescription)"; return }
        }
        l.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            PhoneConnection(conn, server: self).start()
        }
        l.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .ready:
                    let port = l.port?.rawValue ?? Self.preferredPort
                    self.port = port
                    self.address = URL(string: "http://\(ip):\(port)/\(self.token)")
                    self.running = true
                    self.bump()
                    MainActor.assumeIsolated { AccountDevices.shared.lanChanged() }
                case .failed(let e):
                    self.problem = "Stopped: \(e.localizedDescription)"
                    self.stop()
                default: break
                }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() { stop(force: false) }

    /// The "Stop" button only hides the QR while the account receiver needs to stay on.
    func stop(force: Bool) {
        if keepAlive && !force { return }   // the account receiver stays on while signed in
        listener?.cancel()
        port = nil
        listener = nil
        idle?.cancel()
        running = false
        address = nil
    }

    func isValid(token t: String) -> Bool { !token.isEmpty && t == token }

    /// Auto-stop after 15 minutes without activity (no battery drain if forgotten).
    func bump() {
        DispatchQueue.main.async {
            self.idle?.cancel()
            guard !self.keepAlive else { return }
            let w = DispatchWorkItem { [weak self] in self?.stop() }
            self.idle = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60, execute: w)
        }
    }

    func didReceive(_ url: URL, from sender: String? = nil) {
        DispatchQueue.main.async {
            self.received += 1
            ShelfStore.shared.add(urls: [url])
            HUD.shared.show("From \(sender ?? "phone"): \(url.lastPathComponent)", symbol: "iphone.and.arrow.forward", duration: 2)
            ShelfController.shared.reveal()
        }
    }

    func uniqueDestination(_ name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let stem = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        var u = downloads.appendingPathComponent(safe.isEmpty ? "From iPhone" : safe)
        var i = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = downloads.appendingPathComponent(ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)")
            i += 1
        }
        return u
    }

    static func localIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var best: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            let name = String(cString: ifa.ifa_name)
            if name == "en0" { return ip }          // Wi-Fi on most Macs
            if best == nil && (ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.")) { best = ip }
        }
        return best
    }
}

/// One HTTP/1.1 request per connection (Connection: close). Bodies stream straight to disk.
final class PhoneConnection {
    private let conn: NWConnection
    private let server: PhoneDrop
    private var buffer = Data()
    private var remaining = 0
    private var handle: FileHandle?
    private var dest: URL?
    private var isText = false
    private var sender: String?
    private var textData = Data()

    init(_ conn: NWConnection, server: PhoneDrop) {
        self.conn = conn
        self.server = server
    }

    func start() {
        conn.start(queue: server.queue)
        readHeaders()
    }

    private func readHeaders() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, done, error in
            if let data { buffer.append(data) }
            if let r = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
                let rest = buffer[r.upperBound...]
                buffer = Data()
                route(head, body: Data(rest))
            } else if done || error != nil || buffer.count > 64 * 1024 {
                conn.cancel()
            } else {
                readHeaders()
            }
        }
    }

    private func route(_ head: String, body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return reply(400, "text/plain", "Bad request") }
        let method = String(parts[0]), path = String(parts[1])
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let segs = path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard let tok = segs.first, server.isValid(token: tok) else { return reply(404, "text/plain", "Not found") }
        server.bump()

        if method == "GET" && segs.count == 1 {
            return reply(200, "text/html; charset=utf-8", PhonePage.html(token: tok, macName: PhonePage.macName))
        }
        if method == "POST" && segs.count == 2 && (segs[1] == "upload" || segs[1] == "text") {
            let length = Int(headers["content-length"] ?? "") ?? -1
            guard length >= 0, length <= 2_000_000_000 else { return reply(411, "text/plain", "Length required") }
            isText = segs[1] == "text"
            sender = headers["x-sender"].flatMap { $0.removingPercentEncoding }.map { String($0.prefix(64)) }
            if isText {
                textData = body
            } else {
                let raw = headers["x-filename"].flatMap { $0.removingPercentEncoding } ?? "Photo.jpg"
                let d = server.uniqueDestination(raw)
                FileManager.default.createFile(atPath: d.path, contents: nil)
                guard let h = try? FileHandle(forWritingTo: d) else { return reply(500, "text/plain", "Can't save") }
                handle = h
                dest = d
                if !body.isEmpty { h.write(body) }
            }
            remaining = length - body.count
            return remaining <= 0 ? finishBody() : readBody()
        }
        reply(404, "text/plain", "Not found")
    }

    private func readBody() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, done, error in
            if let data, !data.isEmpty {
                if isText { textData.append(data) } else { handle?.write(data) }
                remaining -= data.count
                server.bump()
            }
            if remaining <= 0 { finishBody() }
            else if done || error != nil {
                try? handle?.close()
                if let dest { try? FileManager.default.removeItem(at: dest) }   // incomplete upload
                conn.cancel()
            } else { readBody() }
        }
    }

    private func finishBody() {
        if isText {
            let text = String(decoding: textData, as: UTF8.self)
            let title = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(30)) } ?? "Text"
            let d = server.uniqueDestination("\(title.replacingOccurrences(of: "/", with: "-")).txt")
            try? text.write(to: d, atomically: true, encoding: .utf8)
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            server.didReceive(d, from: sender)
        } else {
            try? handle?.close()
            if let dest { server.didReceive(dest, from: sender) }
        }
        reply(200, "application/json", "{\"ok\":true}")
    }

    private func reply(_ code: Int, _ type: String, _ body: String) {
        let data = Data(body.utf8)
        let status = [200: "OK", 400: "Bad Request", 404: "Not Found", 411: "Length Required", 500: "Error"][code] ?? "OK"
        var head = "HTTP/1.1 \(code) \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + data, completion: .contentProcessed { [conn] _ in conn.cancel() })
    }
}

enum PhonePage {
    /// "Dewey's MacBook Pro" (computed once; Host lookups can be slow).
    static let macName: String = {
        let n = (Host.current().localizedName ?? "Mac").replacingOccurrences(of: "’s", with: "'s")
        return String(n.prefix(48))
    }()

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(token: String, macName: String) -> String {
        let name = escape(macName)
        return #"""
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta name="theme-color" content="#eef1fb" media="(prefers-color-scheme: light)">
        <meta name="theme-color" content="#0b0c12" media="(prefers-color-scheme: dark)">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <title>Send to \#(name)</title>
        <style>
        :root{color-scheme:light dark;--fg:#0b0c10;--muted:#646a78;--card:rgba(255,255,255,.62);--edge:rgba(255,255,255,.75);
          --line:rgba(120,125,140,.18);--a:#3b6cff;--a2:#8b5cf6;--ok:#16a34a;--bad:#dc2626;--bg:#eef1fb}
        @media (prefers-color-scheme:dark){:root{--fg:#f3f5fa;--muted:#a1a7b6;--card:rgba(30,32,42,.62);--edge:rgba(255,255,255,.12);
          --line:rgba(255,255,255,.09);--bg:#0b0c12}}
        *{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
        html,body{margin:0;min-height:100%}
        body{background:var(--bg);color:var(--fg);font:16px/1.45 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;
          -webkit-font-smoothing:antialiased;padding-bottom:calc(110px + env(safe-area-inset-bottom))}
        .blob{position:fixed;border-radius:50%;filter:blur(70px);opacity:.5;z-index:-1;pointer-events:none}
        .b1{width:420px;height:420px;background:#4f7dff;top:-180px;left:-160px}.b2{width:380px;height:380px;background:#a35cff;top:-120px;right:-170px}
        main{max-width:560px;margin:auto;padding:calc(22px + env(safe-area-inset-top)) 18px 0}
        .glass{background:var(--card);border:1px solid var(--edge);border-radius:24px;
          backdrop-filter:blur(26px) saturate(1.6);-webkit-backdrop-filter:blur(26px) saturate(1.6);box-shadow:0 14px 40px rgba(0,0,0,.08)}
        header{display:flex;align-items:center;gap:14px;margin:6px 4px 20px}
        .mac{width:52px;height:52px;border-radius:15px;flex:none;display:grid;place-items:center;
          background:linear-gradient(150deg,var(--a),var(--a2));box-shadow:0 10px 24px rgba(59,108,255,.35)}
        .mac svg{width:28px;height:28px;stroke:#fff;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
        h1{font-size:22px;line-height:1.15;margin:0;letter-spacing:-.02em}
        .status{display:flex;align-items:center;gap:6px;color:var(--muted);font-size:13.5px;margin-top:3px}
        .dot{width:8px;height:8px;border-radius:50%;background:var(--ok);box-shadow:0 0 0 3px rgba(22,163,74,.18)}
        .dot.off{background:var(--bad);box-shadow:0 0 0 3px rgba(220,38,38,.18)}
        .seg{display:flex;padding:4px;gap:4px;border-radius:14px;background:var(--line);margin-bottom:14px}
        .seg button{flex:1;border:0;background:none;color:var(--muted);font:600 14.5px -apple-system,system-ui;padding:9px;border-radius:10px}
        .seg button.on{background:var(--card);color:var(--fg);box-shadow:0 2px 8px rgba(0,0,0,.08)}
        .drop{display:block;text-align:center;padding:34px 18px 30px;border-radius:24px;cursor:pointer;transition:transform .15s,box-shadow .15s}
        .drop:active{transform:scale(.985)}
        .drop.over{box-shadow:0 0 0 3px var(--a),0 14px 40px rgba(59,108,255,.25)}
        .plus{width:64px;height:64px;margin:0 auto 14px;border-radius:20px;display:grid;place-items:center;
          background:linear-gradient(150deg,var(--a),var(--a2));box-shadow:0 12px 26px rgba(59,108,255,.35)}
        .plus svg{width:30px;height:30px;stroke:#fff;stroke-width:2.4;fill:none;stroke-linecap:round}
        .drop b{display:block;font-size:18px;letter-spacing:-.01em}
        .drop span{display:block;color:var(--muted);font-size:14px;margin-top:4px}
        .row2{display:flex;gap:10px;margin-top:12px}
        .chip{flex:1;display:flex;align-items:center;justify-content:center;gap:8px;padding:13px;border-radius:16px;font:600 15px -apple-system,system-ui;
          color:var(--fg);border:1px solid var(--edge);background:var(--card);cursor:pointer}
        .chip svg{width:18px;height:18px;stroke:currentColor;fill:none;stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round}
        input[type=file]{display:none}
        textarea{width:100%;min-height:150px;resize:vertical;border:0;outline:0;background:transparent;color:inherit;
          font:16px/1.45 -apple-system,system-ui;padding:16px 18px}
        .tbar{display:flex;gap:10px;padding:0 12px 12px}
        .btn{flex:1;border:0;border-radius:14px;padding:13px;font:600 16px -apple-system,system-ui;color:#fff;cursor:pointer;
          background:linear-gradient(180deg,#4b7bff,#2f5cf0);box-shadow:0 8px 20px rgba(47,92,240,.35)}
        .btn.ghost{color:var(--fg);background:var(--line);box-shadow:none;flex:none;padding:13px 16px}
        .btn:disabled{opacity:.5}
        h2{font-size:13px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted);margin:24px 6px 8px;font-weight:650;display:flex;justify-content:space-between}
        h2 a{color:var(--a);text-transform:none;letter-spacing:0;font-size:13.5px;text-decoration:none;cursor:pointer}
        .list{padding:6px 14px}
        .item{display:flex;align-items:center;gap:12px;padding:11px 0;border-top:1px solid var(--line)}
        .item:first-child{border-top:0}
        .thumb{width:44px;height:44px;border-radius:11px;flex:none;background:var(--line) center/cover;display:grid;place-items:center;overflow:hidden}
        .thumb svg{width:22px;height:22px;stroke:var(--muted);fill:none;stroke-width:1.7}
        .meta{flex:1;min-width:0}
        .nm{font-size:15px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        .sub{font-size:12.5px;color:var(--muted);margin-top:1px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        .bar{height:4px;border-radius:4px;background:var(--line);margin-top:6px;overflow:hidden}
        .bar i{display:block;height:100%;width:0;border-radius:4px;background:linear-gradient(90deg,var(--a),var(--a2));transition:width .2s}
        .state{flex:none;width:30px;height:30px;display:grid;place-items:center}
        .state svg{width:24px;height:24px}
        .ok svg{stroke:var(--ok);fill:none;stroke-width:2.4;stroke-linecap:round;stroke-linejoin:round}
        .retry{border:0;background:var(--line);color:var(--fg);font:600 13px -apple-system,system-ui;border-radius:10px;padding:6px 10px;cursor:pointer}
        .err .sub{color:var(--bad)}
        .empty{color:var(--muted);text-align:center;font-size:14px;padding:18px 10px}
        .dock{position:fixed;left:0;right:0;bottom:0;padding:12px 18px calc(12px + env(safe-area-inset-bottom));transform:translateY(120%);transition:transform .3s cubic-bezier(.2,.9,.3,1.2)}
        .dock.show{transform:none}
        .dock .glass{max-width:560px;margin:auto;padding:14px 16px;border-radius:20px;display:flex;align-items:center;gap:14px}
        .ring{width:40px;height:40px;flex:none}
        .ring circle{fill:none;stroke-width:4}.ring .t{stroke:var(--line)}.ring .p{stroke:var(--a);stroke-linecap:round;transition:stroke-dashoffset .25s}
        .dock .meta b{font-size:15px}.dock .meta div{font-size:12.5px;color:var(--muted)}
        .toast{position:fixed;left:50%;top:calc(14px + env(safe-area-inset-top));transform:translate(-50%,-200%);transition:transform .3s;visibility:hidden;
          padding:10px 16px;border-radius:14px;font-weight:600;font-size:14.5px;z-index:9;white-space:nowrap}
        .toast.show{transform:translate(-50%,0);visibility:visible}
        .hint{color:var(--muted);font-size:12.5px;text-align:center;margin:14px 10px 0}
        @keyframes pop{0%{transform:scale(.4);opacity:0}70%{transform:scale(1.15)}100%{transform:scale(1);opacity:1}}
        .ok svg{animation:pop .35s ease-out}
        </style></head><body>
        <div class="blob b1"></div><div class="blob b2"></div>
        <div id="toast" class="toast glass"></div>
        <main>
          <header>
            <div class="mac"><svg viewBox="0 0 24 24"><rect x="4" y="5" width="16" height="11" rx="1.8"/><path d="M2 19h20"/></svg></div>
            <div><h1>Send to \#(name)</h1>
              <div class="status"><span id="dot" class="dot"></span><span id="conn">Connected · direct over Wi-Fi</span></div></div>
          </header>

          <div class="seg"><button id="tabF" class="on">Photos &amp; Files</button><button id="tabT">Text or Link</button></div>

          <section id="paneF">
            <label id="drop" class="drop glass" for="any">
              <div class="plus"><svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg></div>
              <b>Choose photos or files</b>
              <span id="dropHint">They land on your Mac’s shelf and in Downloads.</span>
            </label>
            <div class="row2">
              <label class="chip" for="media"><svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="3"/><circle cx="9" cy="10" r="1.8"/><path d="m21 16-5-5-8 8"/></svg>Photos</label>
              <label class="chip" for="any"><svg viewBox="0 0 24 24"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/></svg>Files</label>
            </div>
            <input id="media" type="file" accept="image/*,video/*" multiple>
            <input id="any" type="file" multiple>
          </section>

          <section id="paneT" hidden>
            <div class="glass">
              <textarea id="text" placeholder="Paste a link, a note, a password…"></textarea>
              <div class="tbar"><button id="paste" class="btn ghost" hidden>Paste</button><button id="sendT" class="btn">Send to Mac</button></div>
            </div>
            <p class="hint">Text is copied to your Mac’s clipboard, too.</p>
          </section>

          <h2><span>Sent</span><a id="clear" hidden>Clear</a></h2>
          <div class="glass list" id="list"><div class="empty" id="empty">Nothing sent yet.</div></div>
          <p class="hint">Keep this page open until everything shows ✓.</p>
        </main>

        <div class="dock" id="dock"><div class="glass">
          <svg class="ring" viewBox="0 0 44 44"><circle class="t" cx="22" cy="22" r="18"/><circle class="p" id="ring" cx="22" cy="22" r="18"
            stroke-dasharray="113.1" stroke-dashoffset="113.1" transform="rotate(-90 22 22)"/></svg>
          <div class="meta"><b id="dockT">Sending…</b><div id="dockS"></div></div>
        </div></div>

        <script>
        const base = '/\#(token)';
        const $ = id => document.getElementById(id);
        const list = $('list'), empty = $('empty');
        const ICON_FILE = '<svg viewBox="0 0 24 24"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/></svg>';
        const ICON_TEXT = '<svg viewBox="0 0 24 24"><path d="M5 6h14M5 11h14M5 16h9"/></svg>';
        const ICON_OK = '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" stroke-width="2"/><path d="m7.5 12.5 3 3 6-6.5"/></svg>';
        const queue = []; let active = 0, totalBytes = 0, doneBytes = 0, sentCount = 0, failCount = 0, batchStart = 0;
        const PARALLEL = 2;

        function size(b){ if(b<1e3) return b+' B'; const u=['KB','MB','GB']; let i=-1; do{ b/=1000; i++; }while(b>=1000&&i<2); return b.toFixed(b<10?1:0)+' '+u[i]; }
        function toast(msg, ok=true){ const t=$('toast'); t.textContent=msg; t.style.color= ok?'var(--fg)':'var(--bad)'; t.classList.add('show');
          clearTimeout(toast.h); toast.h=setTimeout(()=>t.classList.remove('show'),2200); }
        function setConn(ok){ $('dot').className = ok ? 'dot' : 'dot off';
          $('conn').textContent = ok ? 'Connected · direct over Wi-Fi' : 'Can’t reach your Mac. Same Wi-Fi? Is D-Tools open?'; }

        // Tabs
        $('tabF').onclick = () => { $('tabF').classList.add('on'); $('tabT').classList.remove('on'); $('paneF').hidden=false; $('paneT').hidden=true; };
        $('tabT').onclick = () => { $('tabT').classList.add('on'); $('tabF').classList.remove('on'); $('paneT').hidden=false; $('paneF').hidden=true; $('text').focus(); };

        // Pickers + drag and drop (desktop browsers)
        for (const id of ['media','any']) $(id).addEventListener('change', e => { add([...e.target.files]); e.target.value=''; });
        const drop = $('drop');
        if (!('ontouchstart' in window)) $('dropHint').textContent = 'Or drag files here. They land on your Mac’s shelf and in Downloads.';
        ['dragenter','dragover'].forEach(ev => document.addEventListener(ev, e => { e.preventDefault(); drop.classList.add('over'); }));
        ['dragleave','drop'].forEach(ev => document.addEventListener(ev, e => { e.preventDefault(); if(ev==='drop'||e.target===document.documentElement) drop.classList.remove('over'); }));
        document.addEventListener('drop', e => { if (e.dataTransfer && e.dataTransfer.files.length) add([...e.dataTransfer.files]); });
        document.addEventListener('paste', e => { const f=[...(e.clipboardData?.files||[])]; if(f.length){ add(f); e.preventDefault(); } });

        function row(name, sub, thumbHTML){
          empty.remove(); $('clear').hidden=false;
          const d=document.createElement('div'); d.className='item';
          d.innerHTML='<div class="thumb"></div><div class="meta"><div class="nm"></div><div class="sub"></div><div class="bar"><i></i></div></div><div class="state"></div>';
          d.querySelector('.nm').textContent=name; d.querySelector('.sub').textContent=sub;
          if (thumbHTML) d.querySelector('.thumb').innerHTML=thumbHTML;
          list.prepend(d); return d;
        }

        function add(files){
          if (!files.length) return;
          if (!active && !queue.length) { totalBytes=0; doneBytes=0; sentCount=0; failCount=0; batchStart=performance.now(); }
          for (const f of files){
            const r=row(f.name, size(f.size)+' · waiting', ICON_FILE);
            if (f.type.startsWith('image/')) { const u=URL.createObjectURL(f); const th=r.querySelector('.thumb'); th.innerHTML=''; th.style.backgroundImage='url("'+u+'")'; }
            totalBytes+=f.size; queue.push({f, r});
          }
          pump(); dock();
        }

        function pump(){ while (active < PARALLEL && queue.length) { active++; send(queue.shift()).finally(()=>{ active--; pump(); dock(); }); } }

        function send(job){
          const {f, r} = job; let last=0, t0=performance.now();
          r.classList.remove('err'); r.querySelector('.state').innerHTML='';
          return new Promise(res => {
            const x=new XMLHttpRequest();
            x.open('POST', base+'/upload'); x.setRequestHeader('X-Filename', encodeURIComponent(f.name));
            x.upload.onprogress = e => { if(!e.lengthComputable) return;
              doneBytes += e.loaded-last; last=e.loaded;
              const s=(performance.now()-t0)/1000, bps=e.loaded/Math.max(s,.2);
              r.querySelector('.bar i').style.width=(e.loaded/e.total*100)+'%';
              r.querySelector('.sub').textContent=size(e.loaded)+' of '+size(e.total)+' · '+size(bps)+'/s'; dock(); };
            const fail = msg => { doneBytes -= last; totalBytes -= f.size; failCount++; r.classList.add('err');
              r.querySelector('.sub').textContent=msg; r.querySelector('.bar i').style.width='0';
              const b=document.createElement('button'); b.className='retry'; b.textContent='Retry';
              b.onclick=()=>{ failCount--; totalBytes+=f.size; queue.push(job); pump(); dock(); };
              r.querySelector('.state').replaceChildren(b); setConn(x.status!==0); res(); };
            x.onload = () => {
              if (x.status===200){ doneBytes += f.size-last; sentCount++; setConn(true);
                r.querySelector('.bar').remove(); r.querySelector('.sub').textContent=size(f.size)+' · on your Mac';
                r.querySelector('.state').className='state ok'; r.querySelector('.state').innerHTML=ICON_OK;
                if (navigator.vibrate) navigator.vibrate(12); res(); }
              else fail(x.status===404 ? 'Link expired. Scan the QR code again.' : 'Failed ('+x.status+')');
            };
            x.onerror = () => fail('Couldn’t reach your Mac');
            x.send(f);
          });
        }

        function dock(){
          const busy = active>0 || queue.length>0;
          $('dock').classList.toggle('show', busy);
          const p = totalBytes ? Math.min(1, doneBytes/totalBytes) : 0;
          $('ring').style.strokeDashoffset = 113.1*(1-p);
          const remaining = queue.length + active;
          $('dockT').textContent = 'Sending '+remaining+(remaining===1?' item':' items')+'…';
          const secs=(performance.now()-batchStart)/1000;
          $('dockS').textContent = Math.round(p*100)+'% · '+size(doneBytes/Math.max(secs,.2))+'/s';
          if (!busy && (sentCount||failCount)) {
            toast(failCount ? (sentCount+' sent, '+failCount+' failed') : (sentCount===1 ? 'Sent to your Mac ✓' : sentCount+' items sent ✓'), !failCount);
            sentCount=0; failCount=0;
          }
        }

        // Text
        if (navigator.clipboard && navigator.clipboard.readText) { $('paste').hidden=false;
          $('paste').onclick = async () => { try { $('text').value = await navigator.clipboard.readText(); } catch(e) { toast('Paste with a long press instead', false); } }; }
        $('sendT').onclick = async () => {
          const t=$('text'), v=t.value; if (!v.trim()) { t.focus(); return; }
          const b=$('sendT'); b.disabled=true; b.textContent='Sending…';
          const r=row(v.split('\n')[0].slice(0,60)||'Text', v.length+' characters', ICON_TEXT);
          try { const ok=(await fetch(base+'/text',{method:'POST',body:v})).ok; setConn(true);
            r.querySelector('.bar').remove();
            if (ok){ r.querySelector('.state').className='state ok'; r.querySelector('.state').innerHTML=ICON_OK; r.querySelector('.sub').textContent='Copied to your Mac’s clipboard'; t.value=''; toast('Sent to your Mac ✓'); }
            else { r.classList.add('err'); r.querySelector('.sub').textContent='Failed'; }
          } catch(e) { setConn(false); r.classList.add('err'); r.querySelector('.bar').remove(); r.querySelector('.sub').textContent='Couldn’t reach your Mac'; }
          b.disabled=false; b.textContent='Send to Mac';
        };

        $('clear').onclick = () => { list.querySelectorAll('.item').forEach(i => { if (!i.querySelector('.bar')) i.remove(); });
          if (!list.querySelector('.item')) { list.append(empty); $('clear').hidden=true; } };
        window.addEventListener('beforeunload', e => { if (active || queue.length) { e.preventDefault(); e.returnValue=''; } });
        </script></body></html>
        """#
    }
}
