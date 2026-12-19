import AppKit
import UniformTypeIdentifiers

/// Puts new screenshots / screen recordings on the shelf as soon as they're saved.
///
/// Watches the screenshot folder itself with a kernel vnode event (no polling, near-zero energy).
/// Reading the folder makes macOS ask once for Desktop access when the folder lives on the Desktop.
final class ScreenshotWatcher: NSObject {
    static let shared = ScreenshotWatcher()

    private var source: DispatchSourceFileSystemObject?
    private var known = Set<String>()
    private var folder: URL?
    private var pending: DispatchWorkItem?

    func setEnabled(_ on: Bool) {
        if on { start() } else { stop() }
    }

    /// Restarts watching (e.g. after the folder changes in Settings).
    func restart() {
        stop()
        if Prefs.shared.screenshotsToShelf { start() }
    }

    func screenshotFolder() -> URL {
        let custom = Prefs.shared.screenshotFolder
        if !custom.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: custom, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: custom, isDirectory: true)
            }
        }
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            let expanded = (loc as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    private(set) var lastError: String?

    private func start() {
        guard source == nil else { return }
        let dir = screenshotFolder()
        folder = dir
        known = Set(listing(dir))
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else {
            lastError = "D-Tools can’t read \(dir.lastPathComponent). Allow Desktop access in System Settings → Privacy & Security → Files & Folders."
            NSLog("D-Tools: can't watch \(dir.path) (errno \(errno))")
            return
        }
        lastError = nil
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: .main)
        src.setEventHandler { [weak self] in self?.folderChanged() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func stop() {
        source?.cancel()
        source = nil
    }

    private func listing(_ dir: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    private func isCapture(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }   // macOS writes ".Screenshot…" first, then renames
        let ext = (name as NSString).pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    private func folderChanged() {
        // Let the write finish, then diff the folder.
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.collect() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    private func collect() {
        guard let dir = folder else { return }
        let now = listing(dir)
        let new = now.filter { !known.contains($0) && isCapture($0) }
        known = Set(now)
        guard !new.isEmpty else { return }
        let urls = new.sorted().map { dir.appendingPathComponent($0) }
        ShelfStore.shared.add(urls: urls)
        ShelfController.shared.reveal()
    }
}
