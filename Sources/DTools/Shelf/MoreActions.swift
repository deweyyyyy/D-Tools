import AppKit
import PDFKit
import Vision
import CoreImage
import NaturalLanguage
import UniformTypeIdentifiers
#if canImport(Translation)
import Translation
#endif

// MARK: - Translate (Thai ↔ English, on-device)

enum Translator {
    enum Failure: LocalizedError {
        case needsNewerMacOS, notInstalled
        var errorDescription: String? {
            switch self {
            case .needsNewerMacOS: return "Translation needs macOS 26 or later."
            case .notInstalled: return "Download Thai and English in System Settings → General → Language & Region → Translation Languages."
            }
        }
    }

    /// Thai text → English, anything else → Thai.
    static func direction(for text: String) -> (from: String, to: String) {
        let r = NLLanguageRecognizer()
        r.processString(String(text.prefix(2000)))
        return r.dominantLanguage == .thai ? ("th", "en") : ("en", "th")
    }

    static func translate(_ text: String, from: String, to: String) async throws -> String {
        #if compiler(>=6.2) && canImport(Translation)
        if #available(macOS 26.0, *) {
            let session = TranslationSession(installedSource: Locale.Language(identifier: from),
                                             target: Locale.Language(identifier: to))
            var out: [String] = []
            for para in text.components(separatedBy: "\n") {
                if para.trimmingCharacters(in: .whitespaces).isEmpty { out.append(para); continue }
                do {
                    out.append(try await session.translate(para).targetText)
                } catch {
                    throw Failure.notInstalled
                }
            }
            return out.joined(separator: "\n")
        }
        #endif
        throw Failure.needsNewerMacOS
    }
}

extension QuickActions {
    static func isText(_ url: URL) -> Bool {
        if ["md", "markdown", "txt", "srt", "vtt", "rtf", "docx"].contains(url.pathExtension.lowercased()) { return true }
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .plainText) || t.conforms(to: .rtf)
    }

    private static func readText(_ url: URL) -> String? {
        if ["rtf", "rtfd", "docx", "doc"].contains(url.pathExtension.lowercased()),
           let a = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
            return a.string
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func translate(_ urls: [URL]) {
        let t = target
        HUD.shared.show("Translating…", symbol: "character.bubble.fill", spinning: true)
        Task {
            var outs: [URL] = []
            var last = ""
            var failure: String?
            for url in urls {
                guard let text = readText(url), !text.isEmpty else { continue }
                let dir = Translator.direction(for: text)
                do {
                    let translated = try await Translator.translate(text, from: dir.from, to: dir.to)
                    let out = QuickActions.outputURL(url.deletingPathExtension().lastPathComponent + " (\(dir.to.uppercased()))",
                                                     "txt", near: url, t)
                    try translated.write(to: out, atomically: true, encoding: .utf8)
                    outs.append(out)
                    last = translated
                } catch {
                    failure = error.localizedDescription
                    break
                }
            }
            let results = outs, copied = last, fail = failure
            await MainActor.run {
                if let fail {
                    HUD.shared.show(fail, symbol: "exclamationmark.triangle.fill", duration: 5)
                    if fail.contains("Translation Languages"),
                       let u = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                        NSWorkspace.shared.open(u)
                    }
                    return
                }
                guard !results.isEmpty else { HUD.shared.show("No text to translate", symbol: "text.badge.xmark"); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copied, forType: .string)
                deliver(results, t, message: "Translated & copied · added to shelf", symbol: "character.bubble.fill")
            }
        }
    }

    // MARK: - Remove background (Vision, on-device)

    static func removeBackground(_ url: URL) -> URL? {
        guard let cg = cgImage(url, maxPixel: 4096) else { return nil }
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg)
        do {
            try handler.perform([req])
            guard let res = req.results?.first, !res.allInstances.isEmpty else { return nil }
            let buffer = try res.generateMaskedImage(ofInstances: res.allInstances, from: handler, croppedToInstancesExtent: true)
            let ci = CIImage(cvPixelBuffer: buffer)
            guard let out = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
            return write(out, name: base(url) + " (no background)", type: .png, quality: 1, near: url)
        } catch {
            return nil
        }
    }

    // MARK: - PDF merge / split / extract / rotate

    static func mergePDFs(_ urls: [URL]) {
        let t = target
        let files = urls.filter { isPDF($0) || isImage($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard files.count > 1 else { HUD.shared.show("Pick 2 or more PDFs or images", symbol: "doc.on.doc"); return }
        HUD.shared.show("Merging \(files.count) files…", spinning: true)
        queue.async {
            active = t
            let doc = PDFDocument()
            for f in files {
                if isPDF(f), let src = PDFDocument(url: f) {
                    for i in 0..<src.pageCount {
                        if let p = src.page(at: i)?.copy() as? PDFPage { doc.insert(p, at: doc.pageCount) }
                    }
                } else if let cg = cgImage(f, maxPixel: 3000),
                          let p = PDFPage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))) {
                    doc.insert(p, at: doc.pageCount)
                }
            }
            let out = outURL("Merged (\(files.count) files)", "pdf", near: files[0])
            let ok = doc.pageCount > 0 && doc.write(to: out)
            DispatchQueue.main.async {
                if ok { deliver([out], t, message: "Merged \(doc.pageCount) pages · added to shelf", symbol: "doc.on.doc.fill") }
                else { HUD.shared.show("Couldn’t merge those files", symbol: "exclamationmark.triangle.fill") }
            }
        }
    }

    static func splitPDF(_ pdfs: [URL]) {
        let t = target
        HUD.shared.show("Splitting…", spinning: true)
        queue.async {
            active = t
            var outs: [URL] = []
            var pages = 0
            for pdf in pdfs {
                guard let src = PDFDocument(url: pdf), src.pageCount > 1 else { continue }
                var folder: URL?
                if t == .beside {
                    let f = pdf.deletingLastPathComponent().appendingPathComponent(base(pdf) + " (pages)")
                    var dir = f; var i = 2
                    while FileManager.default.fileExists(atPath: dir.path) { dir = URL(fileURLWithPath: f.path + " \(i)"); i += 1 }
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    folder = dir
                }
                for i in 0..<src.pageCount {
                    guard let p = src.page(at: i)?.copy() as? PDFPage else { continue }
                    let one = PDFDocument()
                    one.insert(p, at: 0)
                    let out = folder.map { $0.appendingPathComponent("Page \(i + 1).pdf") }
                        ?? outURL("\(base(pdf)) - page \(i + 1)", "pdf", near: pdf)
                    if one.write(to: out) { pages += 1; if folder == nil { outs.append(out) } }
                }
                if let folder { outs.append(folder) }
            }
            DispatchQueue.main.async {
                if pages == 0 { HUD.shared.show("Nothing to split (1-page PDF?)", symbol: "doc"); return }
                deliver(outs, t, message: "Split into \(pages) PDFs · added to shelf", symbol: "rectangle.split.3x1.fill")
            }
        }
    }

    /// "1-3, 5, 8-10" → [0,1,2,4,7,8,9]
    static func parsePages(_ s: String, count: Int) -> [Int] {
        var out: [Int] = []
        for part in s.split(whereSeparator: { $0 == "," || $0 == " " }) where !part.isEmpty {
            let r = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if r.count == 2, r[0] <= r[1] { out += Array(r[0]...r[1]) }
            else if r.count == 1 { out.append(r[0]) }
        }
        return out.map { $0 - 1 }.filter { $0 >= 0 && $0 < count }
    }

    static func extractPages(_ pdf: URL) {
        let t = target
        guard let src = PDFDocument(url: pdf) else { return }
        guard let spec = Prompt.text("Extract pages from “\(pdf.lastPathComponent)”",
                                     message: "It has \(src.pageCount) pages. Example: 1-3, 5, 8-10",
                                     placeholder: "1-3, 5", ok: "Extract") else { return }
        let idx = parsePages(spec, count: src.pageCount)
        guard !idx.isEmpty else { HUD.shared.show("No valid pages in “\(spec)”", symbol: "number"); return }
        queue.async {
            active = t
            let doc = PDFDocument()
            for i in idx { if let p = src.page(at: i)?.copy() as? PDFPage { doc.insert(p, at: doc.pageCount) } }
            let label = spec.replacingOccurrences(of: " ", with: "")
            let out = outURL("\(base(pdf)) (pages \(label))", "pdf", near: pdf)
            let ok = doc.write(to: out)
            DispatchQueue.main.async {
                if ok { deliver([out], t, message: "Extracted \(idx.count) pages · added to shelf", symbol: "doc.badge.plus") }
            }
        }
    }

    static func rotatePDFs(_ pdfs: [URL], degrees: Int) {
        run("Rotating", pdfs) { pdf in
            guard let doc = PDFDocument(url: pdf) else { return nil }
            for i in 0..<doc.pageCount { if let p = doc.page(at: i) { p.rotation = (p.rotation + degrees + 360) % 360 } }
            let out = outURL(base(pdf) + " (rotated)", "pdf", near: pdf)
            return doc.write(to: out) ? out : nil
        }
    }

    // MARK: - Bulk rename (in place)

    static func bulkRename(_ urls: [URL]) {
        let files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else { return }
        let suggestion = files.count > 1 ? "\(base(files[0]))_##" : base(files[0])
        guard let pattern = Prompt.text("Rename \(files.count) file\(files.count == 1 ? "" : "s")",
                                        message: "Use # for numbers, e.g. Thesis_Fig_## → Thesis_Fig_01, Thesis_Fig_02…",
                                        placeholder: "Thesis_Fig_##", initial: suggestion, ok: "Rename") else { return }
        let hashes = pattern.filter { $0 == "#" }.count
        let digits = max(hashes, String(files.count).count)
        var map: [URL: URL] = [:]
        var skipped = 0
        for (i, f) in files.enumerated() {
            let n = String(format: "%0\(digits)d", i + 1)
            var name: String
            if hashes > 0, let r = pattern.range(of: String(repeating: "#", count: hashes)) {
                name = pattern.replacingCharacters(in: r, with: n)
            } else {
                name = files.count > 1 ? "\(pattern)_\(n)" : pattern
            }
            name = name.replacingOccurrences(of: "/", with: "-")
            let ext = f.pathExtension
            let dest = f.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            if dest == f { continue }
            if FileManager.default.fileExists(atPath: dest.path) { skipped += 1; continue }
            do { try FileManager.default.moveItem(at: f, to: dest); map[f] = dest } catch { skipped += 1 }
        }
        store.renamed(map)
        if target == .beside { NSWorkspace.shared.activateFileViewerSelecting(Array(map.values)) }
        HUD.shared.show(skipped > 0 ? "Renamed \(map.count), skipped \(skipped) (name taken)" : "Renamed \(map.count) file\(map.count == 1 ? "" : "s")",
                        symbol: "character.cursor.ibeam")
    }
}
