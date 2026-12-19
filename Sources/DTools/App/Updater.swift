import AppKit
import Combine

/// In-app updates without reinstalling.
///
/// • Local builds: watches ~/Developer/D-Tools/dist for a newer D-Tools.app (event-driven, no polling).
/// • Remote feed (optional): a JSON file like {"build": 202612161830, "version": "1.2", "url": "https://…/D-Tools.zip", "notes": "…"}.
/// When a newer build is found it swaps the app in place and relaunches in about a second.
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Available: Equatable {
        let version: String
        let build: Int
        let notes: String?
        let source: Source
        enum Source: Equatable { case local(URL), remote(URL) }
    }

    @Published private(set) var available: Available?
    @Published private(set) var status: String?
    @Published private(set) var busy = false

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0

    private var watcher: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var remoteTimer: Timer?

    var localDist: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer/D-Tools/dist", isDirectory: true)
    }

    func start() {
        watchLocal()
        checkNow(silent: true)
        // Remote feed (if configured): every 6 hours, with generous timer tolerance.
        remoteTimer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in
            self?.checkRemote(silent: true)
        }
        remoteTimer?.tolerance = 900
        // Also check right after the Mac wakes up (cheap: one small JSON request).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self?.checkRemote(silent: true) }
        }
    }

    func checkNow(silent: Bool = false) {
        checkLocal()
        checkRemote(silent: silent)
        if !silent && available == nil { status = "You’re up to date (build \(currentBuild))." }
    }

    // MARK: Local dev builds

    private func watchLocal() {
        let fd = open(localDist.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: .main)
        src.setEventHandler { [weak self] in
            // A build writes many files; wait until it settles.
            self?.debounce?.cancel()
            let w = DispatchWorkItem { self?.checkLocal() }
            self?.debounce = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func checkLocal() {
        let app = localDist.appendingPathComponent("D-Tools.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let b = Int(info["CFBundleVersion"] as? String ?? ""), b > currentBuild else { return }
        let v = info["CFBundleShortVersionString"] as? String ?? currentVersion
        available = Available(version: v, build: b, notes: nil, source: .local(app))
        if Prefs.shared.autoUpdate { install() }
        else { HUD.shared.show("D-Tools update ready · open the menu to install", symbol: "arrow.down.circle.fill", duration: 3) }
    }

    // MARK: Remote feed

    private func checkRemote(silent: Bool) {
        guard let feed = URL(string: Prefs.shared.updateFeedURL), feed.scheme?.hasPrefix("http") == true else { return }
        URLSession.shared.dataTask(with: feed) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let build = (json["build"] as? Int) ?? Int(json["build"] as? String ?? ""),
                  let urlStr = json["url"] as? String, let url = URL(string: urlStr) else { return }
            DispatchQueue.main.async {
                guard build > self.currentBuild else {
                    if !silent { self.status = "You’re up to date (build \(self.currentBuild))." }
                    return
                }
                // Local dev builds win if both exist.
                if case .local = self.available?.source { return }
                self.available = Available(version: json["version"] as? String ?? "", build: build,
                                           notes: json["notes"] as? String, source: .remote(url))
                if Prefs.shared.autoUpdate { self.install() }
                else { HUD.shared.show("D-Tools \(self.available?.version ?? "") is ready · open the menu to update", symbol: "arrow.down.circle.fill", duration: 3) }
            }
        }.resume()
    }

    // MARK: Install

    func install() {
        guard let a = available, !busy else { return }
        busy = true
        status = "Updating…"
        switch a.source {
        case .local(let app):
            swap(in: app)
        case .remote(let zipURL):
            URLSession.shared.downloadTask(with: zipURL) { [weak self] tmp, _, error in
                guard let self else { return }
                guard let tmp, error == nil else {
                    DispatchQueue.main.async { self.fail("Download failed.") }; return
                }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dtools-update-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-x", "-k", tmp.path, dir.path]
                try? p.run(); p.waitUntilExit()
                let app = dir.appendingPathComponent("D-Tools.app")
                DispatchQueue.main.async {
                    if FileManager.default.fileExists(atPath: app.path) { self.swap(in: app) }
                    else { self.fail("The update file didn’t contain D-Tools.app.") }
                }
            }.resume()
        }
    }

    private func fail(_ msg: String) {
        busy = false
        status = msg
        HUD.shared.show(msg, symbol: "exclamationmark.triangle.fill")
    }

    /// Copies the new app aside, then a tiny detached script waits for us to quit,
    /// replaces the bundle and relaunches it.
    private func swap(in newApp: URL) {
        let target = Bundle.main.bundleURL
        if target.standardizedFileURL.path == newApp.standardizedFileURL.path {
            busy = false; available = nil; return
        }
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("D-Tools-next-\(UUID().uuidString).app")
        do {
            try FileManager.default.copyItem(at: newApp, to: staged)
        } catch {
            fail("Couldn’t prepare the update."); return
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(target.path)"
        /usr/bin/ditto "\(staged.path)" "\(target.path)"
        rm -rf "\(staged.path)"
        /usr/bin/xattr -dr com.apple.quarantine "\(target.path)" 2>/dev/null
        open "\(target.path)"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        do { try p.run() } catch { fail("Couldn’t start the updater."); return }
        HUD.shared.show("Updating D-Tools to build \(available?.build ?? 0)…", symbol: "arrow.triangle.2.circlepath", duration: 1)
        AudioCenter.shared.tearDownAllTaps()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
    }
}
