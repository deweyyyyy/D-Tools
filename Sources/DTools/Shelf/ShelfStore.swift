import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct ShelfItem: Identifiable, Equatable, Codable {
    var id: UUID
    var url: URL
    /// Files D-Tools created itself (dropped text, images, conversions, OCR…). Deleted when removed.
    let isGenerated: Bool
    var name: String { url.lastPathComponent }

    init(url: URL, isGenerated: Bool) {
        self.id = UUID()
        self.url = url
        self.isGenerated = isGenerated
    }
}

/// A named collection of items. The first shelf is the temporary "Shelf";
/// pinned shelves ("Thesis figures", "Genwit clip"…) are saved across restarts.
struct ShelfSet: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var pinned: Bool
    var items: [ShelfItem]
}

final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    /// Items of the shelf currently shown.
    @Published private(set) var items: [ShelfItem] = []
    @Published private(set) var shelves: [ShelfSet] = []
    @Published private(set) var currentID: UUID
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    let storageDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("D-Tools/Shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var savedFile: URL { storageDir.appendingPathComponent("shelves.json") }

    var isEmpty: Bool { items.isEmpty }
    var current: ShelfSet { shelves.first { $0.id == currentID } ?? shelves[0] }
    var pinnedShelves: [ShelfSet] { shelves.filter(\.pinned) }

    private init() {
        let temp = ShelfSet(id: UUID(), name: "Shelf", pinned: false, items: [])
        currentID = temp.id
        var pinned: [ShelfSet] = []
        if let data = try? Data(contentsOf: savedFile),
           let saved = try? JSONDecoder().decode([ShelfSet].self, from: data) {
            pinned = saved.map { s in
                var s = s
                s.items = s.items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
                return s
            }
        }
        shelves = [temp] + pinned
        cleanOrphans()
    }

    // MARK: Shelves

    func switchTo(_ id: UUID) {
        guard shelves.contains(where: { $0.id == id }) else { return }
        currentID = id
        items = current.items
        items.filter { thumbnails[$0.id] == nil }.forEach(makeThumbnail)
    }

    /// Creates a new empty pinned shelf and shows it.
    func newPinnedShelf(named name: String) {
        let s = ShelfSet(id: UUID(), name: name, pinned: true, items: [])
        shelves.append(s)
        save()
        switchTo(s.id)
    }

    /// Moves everything on the temporary shelf into a new pinned shelf.
    func pinCurrent(as name: String) {
        if current.pinned { rename(currentID, to: name); return }
        let s = ShelfSet(id: UUID(), name: name, pinned: true, items: items)
        shelves.append(s)
        if let i = shelves.firstIndex(where: { $0.id == currentID }) { shelves[i].items = [] }
        save()
        switchTo(s.id)
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = shelves.firstIndex(where: { $0.id == id }) else { return }
        shelves[i].name = name
        save()
        objectWillChange.send()
    }

    func deleteShelf(_ id: UUID) {
        guard let i = shelves.firstIndex(where: { $0.id == id }), shelves[i].pinned else { return }
        for item in shelves[i].items where item.isGenerated { try? FileManager.default.removeItem(at: item.url) }
        shelves.remove(at: i)
        save()
        switchTo(shelves[0].id)
    }

    // MARK: Items

    func add(urls: [URL], generated: Bool = false) {
        let existing = Set(items.map(\.url.standardizedFileURL))
        let new = urls.filter { !existing.contains($0.standardizedFileURL) }
            .map { ShelfItem(url: $0, isGenerated: generated) }
        guard !new.isEmpty else { return }
        items.append(contentsOf: new)
        commit()
        new.forEach(makeThumbnail)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        thumbnails[item.id] = nil
        if item.isGenerated { try? FileManager.default.removeItem(at: item.url) }
        commit()
    }

    /// Moves an item to another shelf (keeps generated files).
    func move(_ item: ShelfItem, to shelfID: UUID) {
        guard let dst = shelves.firstIndex(where: { $0.id == shelfID }) else { return }
        items.removeAll { $0.id == item.id }
        commit()
        if !shelves[dst].items.contains(where: { $0.url == item.url }) { shelves[dst].items.append(item) }
        if shelves[dst].pinned { save() }
        objectWillChange.send()
    }

    /// Updates items after files were renamed on disk (bulk rename).
    func renamed(_ map: [URL: URL]) {
        for i in shelves.indices {
            for j in shelves[i].items.indices {
                if let n = map[shelves[i].items[j].url] { shelves[i].items[j].url = n }
            }
        }
        items = current.items
        if shelves.contains(where: \.pinned) { save() }
    }

    func remove(ids: Set<UUID>) {
        for item in items where ids.contains(item.id) { remove(item) }
    }

    func clear() { for item in items { remove(item) } }

    func pruneMissing() {
        for item in items where !FileManager.default.fileExists(atPath: item.url.path) { remove(item) }
    }

    private func commit() {
        guard let i = shelves.firstIndex(where: { $0.id == currentID }) else { return }
        shelves[i].items = items
        if shelves[i].pinned { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(pinnedShelves) {
            try? data.write(to: savedFile, options: .atomic)
        }
    }

    /// Removes generated files left over from the previous temporary shelf.
    private func cleanOrphans() {
        let keep = Set(pinnedShelves.flatMap(\.items).map { $0.url.standardizedFileURL.path })
        guard let entries = try? FileManager.default.contentsOfDirectory(at: storageDir, includingPropertiesForKeys: nil) else { return }
        for e in entries where e.lastPathComponent != "shelves.json" {
            let p = e.standardizedFileURL.path
            if !keep.contains(where: { $0 == p || $0.hasPrefix(p + "/") }) { try? FileManager.default.removeItem(at: e) }
        }
    }

    // MARK: Thumbnails

    func icon(for item: ShelfItem) -> NSImage {
        thumbnails[item.id] ?? NSWorkspace.shared.icon(forFile: item.url.path)
    }

    private func makeThumbnail(_ item: ShelfItem) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 128, height: 128),
                                               scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let rep else { return }
            let image = rep.nsImage
            DispatchQueue.main.async { self?.thumbnails[item.id] = image }
        }
    }

    // MARK: Importing non-file drops

    func importText(_ text: String) {
        let url = uniqueURL(name: Self.title(from: text), ext: "txt")
        if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { add(urls: [url], generated: true) }
    }

    func importWebLink(_ link: URL) {
        let plist: [String: Any] = ["URL": link.absoluteString]
        let url = uniqueURL(name: link.host ?? "Link", ext: "webloc")
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
           (try? data.write(to: url)) != nil {
            add(urls: [url], generated: true)
        }
    }

    func importImage(_ image: NSImage) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let url = uniqueURL(name: "Image", ext: "png")
        if (try? png.write(to: url)) != nil { add(urls: [url], generated: true) }
    }

    func uniqueURL(name: String, ext: String) -> URL {
        var url = storageDir.appendingPathComponent(name).appendingPathExtension(ext)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = storageDir.appendingPathComponent("\(name) \(i)").appendingPathExtension(ext)
            i += 1
        }
        return url
    }

    private static func title(from text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Text"
        let cleaned = first.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined()
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Text" : String(cleaned.prefix(40))
    }
}
