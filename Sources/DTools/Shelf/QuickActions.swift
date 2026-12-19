import AppKit
import ImageIO
import PDFKit
import Vision
import UniformTypeIdentifiers
import AVFoundation

/// Non-destructive file actions. Results are written next to the shelf's own
/// storage and added to the shelf, so originals are never touched.
enum QuickActions {
    static let queue = DispatchQueue(label: "dtools.quickactions", qos: .userInitiated)
    static var store: ShelfStore { .shared }

    /// Where results go: the shelf (default) or next to the original file (Finder services).
    enum Target { case shelf, beside }
    static var target: Target = .shelf
    static var active: Target = .shelf   // only touched on `queue`

    /// Picks an output path for the current target.
    static func outURL(_ name: String, _ ext: String, near source: URL) -> URL {
        guard active == .beside else { return store.uniqueURL(name: name, ext: ext) }
        let dir = source.deletingLastPathComponent()
        var url = dir.appendingPathComponent(name).appendingPathExtension(ext)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(name) \(i)").appendingPathExtension(ext); i += 1
        }
        return url
    }

    /// Output path for an explicit target (for async work that doesn't run on `queue`).
    static func outputURL(_ name: String, _ ext: String, near source: URL, _ t: Target) -> URL {
        let prev = active
        active = t
        defer { active = prev }
        return outURL(name, ext, near: source)
    }

    /// Hands results to the shelf, or selects them in Finder.
    static func deliver(_ outs: [URL], _ t: Target, message: String, symbol: String) {
        if t == .beside {
            NSWorkspace.shared.activateFileViewerSelecting(outs)
            HUD.shared.show(message.replacingOccurrences(of: "to shelf", with: "next to the original"), symbol: symbol)
        } else {
            store.add(urls: outs, generated: true)
            HUD.shared.show(message, symbol: symbol)
            ShelfController.shared.reveal()
        }
    }

    static func isPDF(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) ?? false)
    }

    static func isImage(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false)
    }

    /// Builds the "Quick Actions" submenu for some files.
    static func menuItem(for urls: [URL]) -> NSMenuItem {
        let images = urls.filter(isImage)
        let sub = NSMenu()
        let n = images.count

        if n > 0 {
            let label = n > 1 ? " (\(n))" : ""
            sub.addItem(ClosureMenuItem("Compress Image\(label)", symbol: "arrow.down.right.and.arrow.up.left") {
                run("Compressing", images) { compress($0) }
            })
            if images.contains(where: { ["heic", "heif", "png", "tiff", "webp"].contains($0.pathExtension.lowercased()) }) {
                sub.addItem(ClosureMenuItem("Convert to JPG\(label)", symbol: "photo") {
                    run("Converting", images) { convert($0, to: .jpeg, quality: 0.9) }
                })
            }
            sub.addItem(ClosureMenuItem("Convert to PNG\(label)", symbol: "photo.on.rectangle") {
                run("Converting", images) { convert($0, to: .png, quality: 1) }
            })
            let resize = NSMenu()
            for (title, px) in [("Large · 2560 px", 2560), ("Full HD · 1920 px", 1920), ("HD · 1280 px", 1280),
                                ("Small · 800 px", 800), ("Icon · 512 px", 512)] {
                resize.addItem(ClosureMenuItem(title) { run("Resizing", images) { self.resize($0, maxPixel: px) } })
            }
            let r = NSMenuItem(title: "Resize\(label)", action: nil, keyEquivalent: "")
            r.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
            r.submenu = resize
            sub.addItem(r)
            sub.addItem(ClosureMenuItem(n > 1 ? "Make PDF from \(n) Images" : "Make PDF", symbol: "doc.richtext") {
                makePDF(images)
            })
            sub.addItem(ClosureMenuItem("Extract Text (OCR)", symbol: "text.viewfinder") { ocr(images) })
            sub.addItem(ClosureMenuItem("Remove Background\(label)", symbol: "person.crop.rectangle.badge.plus") {
                run("Removing background from", images) { removeBackground($0) }
            })
            sub.addItem(.separator())
        }
        let pdfs = urls.filter(isPDF)
        if !pdfs.isEmpty {
            let label = pdfs.count > 1 ? " (\(pdfs.count) PDFs)" : ""
            sub.addItem(ClosureMenuItem("Compress PDF\(label)", symbol: "arrow.down.doc") { compressPDF(pdfs) })
            sub.addItem(ClosureMenuItem("PDF to PNG Images\(label)", symbol: "photo.stack") { pdfToImages(pdfs, as: .png) })
            sub.addItem(ClosureMenuItem("PDF to JPG Images\(label)", symbol: "photo.stack.fill") { pdfToImages(pdfs, as: .jpeg) })
            sub.addItem(ClosureMenuItem("Split into Pages", symbol: "rectangle.split.3x1") { splitPDF(pdfs) })
            if pdfs.count == 1 {
                sub.addItem(ClosureMenuItem("Extract Pages…", symbol: "doc.badge.plus") { extractPages(pdfs[0]) })
            }
            sub.addItem(ClosureMenuItem("Rotate Right", symbol: "rotate.right") { rotatePDFs(pdfs, degrees: 90) })
            sub.addItem(ClosureMenuItem("Rotate Left", symbol: "rotate.left") { rotatePDFs(pdfs, degrees: -90) })
            sub.addItem(.separator())
        }
        let mergeable = urls.filter { isPDF($0) || isImage($0) }
        if mergeable.count > 1 && !pdfs.isEmpty {
            sub.addItem(ClosureMenuItem("Merge \(mergeable.count) into One PDF", symbol: "doc.on.doc") { mergePDFs(mergeable) })
            sub.addItem(.separator())
        }
        let videos = urls.filter(VideoTools.isVideo)
        if !videos.isEmpty {
            sub.addItem(ClosureMenuItem("Compress Video for LINE (720p)", symbol: "film.stack") { VideoTools.compress(videos) })
            sub.addItem(ClosureMenuItem("Compress Video (1080p)", symbol: "film.stack") {
                VideoTools.compress(videos, preset: AVAssetExportPreset1920x1080, label: "1080p")
            })
            sub.addItem(ClosureMenuItem("Convert to MP4", symbol: "film") { VideoTools.toMP4(videos) })
            sub.addItem(ClosureMenuItem("Make GIF", symbol: "photo.stack") { VideoTools.toGIF(videos) })
            sub.addItem(ClosureMenuItem("Extract Audio", symbol: "waveform") { VideoTools.extractAudio(videos) })
            if videos.count == 1 {
                sub.addItem(ClosureMenuItem("Trim…", symbol: "scissors") { VideoTools.trim(videos[0]) })
            }
            sub.addItem(.separator())
        }
        let texts = urls.filter(isText)
        if !texts.isEmpty {
            sub.addItem(ClosureMenuItem("Translate Thai ↔ English", symbol: "character.bubble") { translate(texts) })
            sub.addItem(.separator())
        }
        sub.addItem(ClosureMenuItem(urls.count > 1 ? "Rename \(urls.count) Files…" : "Rename…", symbol: "character.cursor.ibeam") {
            bulkRename(urls)
        })
        sub.addItem(ClosureMenuItem(urls.count > 1 ? "Zip \(urls.count) Items" : "Zip", symbol: "doc.zipper") { zip(urls) })

        let item = NSMenuItem(title: "Quick Actions", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
        item.submenu = sub
        return item
    }

    // MARK: Runner

    static func run(_ verb: String, _ inputs: [URL], _ work: @escaping (URL) -> URL?) {
        let t = target
        HUD.shared.show("\(verb) \(inputs.count) file\(inputs.count == 1 ? "" : "s")…", spinning: true)
        queue.async {
            active = t
            let outs = inputs.compactMap(work)
            DispatchQueue.main.async {
                if outs.isEmpty { HUD.shared.show("Couldn’t process that file", symbol: "exclamationmark.triangle.fill") }
                else { deliver(outs, t, message: "Added \(outs.count) to shelf", symbol: "tray.and.arrow.down.fill") }
            }
        }
    }

    static func base(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    // MARK: Images

    static func cgImage(_ url: URL, maxPixel: Int? = nil) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true  // respect EXIF rotation (phone photos)
        ]
        if let maxPixel { opts[kCGImageSourceThumbnailMaxPixelSize] = maxPixel }
        else {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 4096
            let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 4096
            opts[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func write(_ image: CGImage, name: String, type: UTType, quality: Double, near source: URL) -> URL? {
        let ext = type == .png ? "png" : "jpg"
        let out = outURL(name, ext, near: source)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out : nil
    }

    static func compress(_ url: URL) -> URL? {
        // Cap very large photos at 2560 px and re-encode as JPEG at 70%: usually 5–10× smaller.
        guard let img = cgImage(url, maxPixel: 2560) else { return nil }
        return write(img, name: base(url) + " (compressed)", type: .jpeg, quality: 0.7, near: url)
    }

    static func convert(_ url: URL, to type: UTType, quality: Double) -> URL? {
        guard let img = cgImage(url) else { return nil }
        return write(img, name: base(url), type: type, quality: quality, near: url)
    }

    static func resize(_ url: URL, maxPixel: Int) -> URL? {
        guard let img = cgImage(url, maxPixel: maxPixel) else { return nil }
        let isPNG = url.pathExtension.lowercased() == "png"
        return write(img, name: base(url) + " (\(maxPixel)px)", type: isPNG ? .png : .jpeg, quality: 0.88, near: url)
    }

    // MARK: PDF

    static func makePDF(_ images: [URL]) {
        let t = target
        HUD.shared.show("Making PDF…", spinning: true)
        queue.async {
            active = t
            let doc = PDFDocument()
            for (i, url) in images.enumerated() {
                guard let cg = cgImage(url, maxPixel: 3000) else { continue }
                let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                if let page = PDFPage(image: ns) { doc.insert(page, at: doc.pageCount) }
                _ = i
            }
            let name = images.count == 1 ? base(images[0]) : "Images (\(images.count) pages)"
            let out = outURL(name, "pdf", near: images[0])
            let ok = doc.pageCount > 0 && doc.write(to: out)
            DispatchQueue.main.async {
                if ok {
                    deliver([out], t, message: "PDF with \(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s") added to shelf", symbol: "doc.richtext.fill")
                } else {
                    HUD.shared.show("Couldn’t make the PDF", symbol: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    // MARK: PDF tools

    static func sizeString(_ url: URL) -> String {
        let b = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    /// Re-saves PDFs with images as JPEG, downsampled for screen. Text stays sharp (vector).
    static func compressPDF(_ pdfs: [URL]) {
        let t = target
        HUD.shared.show("Compressing \(pdfs.count) PDF\(pdfs.count == 1 ? "" : "s")…", spinning: true)
        queue.async {
            active = t
            var outs: [URL] = []
            var before: Int64 = 0, after: Int64 = 0
            for pdf in pdfs {
                guard let doc = PDFDocument(url: pdf) else { continue }
                let out = outURL(base(pdf) + " (compressed)", "pdf", near: pdf)
                let ok = doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
                guard ok else { continue }
                before += Int64((try? pdf.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                after += Int64((try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                outs.append(out)
            }
            let b = ByteCountFormatter.string(fromByteCount: before, countStyle: .file)
            let a = ByteCountFormatter.string(fromByteCount: after, countStyle: .file)
            DispatchQueue.main.async {
                if outs.isEmpty { HUD.shared.show("Couldn’t compress that PDF", symbol: "exclamationmark.triangle.fill"); return }
                let msg = after < before ? "PDF compressed: \(b) → \(a), added to shelf" : "PDF was already small (\(a)), added to shelf"
                deliver(outs, t, message: msg, symbol: "arrow.down.doc.fill")
            }
        }
    }

    /// Renders every page at ~200 dpi. Many pages → a folder of images (Finder) or one item per page (shelf).
    static func pdfToImages(_ pdfs: [URL], as type: UTType) {
        let t = target
        HUD.shared.show("Converting PDF pages…", spinning: true)
        queue.async {
            active = t
            let ext = type == .png ? "png" : "jpg"
            var outs: [URL] = []
            var pages = 0
            for pdf in pdfs {
                guard let doc = PDFDocument(url: pdf), doc.pageCount > 0 else { continue }
                var folder: URL?
                if doc.pageCount > 1 && t == .beside {
                    let dir = outURL(base(pdf) + " (pages)", "", near: pdf)
                    let clean = URL(fileURLWithPath: dir.path.hasSuffix(".") ? String(dir.path.dropLast()) : dir.path)
                    try? FileManager.default.createDirectory(at: clean, withIntermediateDirectories: true)
                    folder = clean
                }
                for i in 0..<doc.pageCount {
                    guard let page = doc.page(at: i), let cg = render(page) else { continue }
                    let name = doc.pageCount == 1 ? base(pdf) : "\(base(pdf)) - page \(i + 1)"
                    let out: URL
                    if let folder {
                        out = folder.appendingPathComponent("Page \(i + 1)").appendingPathExtension(ext)
                    } else {
                        out = outURL(name, ext, near: pdf)
                    }
                    guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { continue }
                    CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                    if CGImageDestinationFinalize(dest) {
                        pages += 1
                        if folder == nil { outs.append(out) }
                    }
                }
                if let folder { outs.append(folder) }
            }
            DispatchQueue.main.async {
                if pages == 0 { HUD.shared.show("Couldn’t read that PDF", symbol: "exclamationmark.triangle.fill"); return }
                deliver(outs, t, message: "\(pages) page image\(pages == 1 ? "" : "s") added to shelf", symbol: "photo.stack.fill")
            }
        }
    }

    static func render(_ page: PDFPage, dpi: CGFloat = 200, maxSide: CGFloat = 5000) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        var scale = dpi / 72
        scale = min(scale, maxSide / max(box.width, box.height))
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    // MARK: Zip

    static func zip(_ urls: [URL]) {
        let t = target
        HUD.shared.show("Zipping…", spinning: true)
        queue.async {
            active = t
            let fm = FileManager.default
            let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archive"
            let out = outURL(name, "zip", near: urls[0])
            var source = urls[0]
            var tempDir: URL?
            if urls.count > 1 {
                // Gather copies into one folder so the archive has a clean layout.
                let dir = fm.temporaryDirectory.appendingPathComponent("dtools-zip-\(UUID().uuidString)/Archive")
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for u in urls { try? fm.copyItem(at: u, to: dir.appendingPathComponent(u.lastPathComponent)) }
                source = dir
                tempDir = dir.deletingLastPathComponent()
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, out.path]
            try? p.run()
            p.waitUntilExit()
            if let tempDir { try? fm.removeItem(at: tempDir) }
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async {
                if ok {
                    deliver([out], t, message: "Zip added to shelf", symbol: "doc.zipper")
                } else {
                    HUD.shared.show("Couldn’t create the zip", symbol: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    // MARK: OCR (Thai + English)

    static func ocr(_ images: [URL]) {
        let t = target
        HUD.shared.show("Reading text…", spinning: true)
        queue.async {
            active = t
            var chunks: [String] = []
            for url in images {
                guard let cg = cgImage(url, maxPixel: 4000) else { continue }
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                let supported = (try? req.supportedRecognitionLanguages()) ?? []
                req.recognitionLanguages = ["th-TH", "en-US"].filter { supported.contains($0) }
                if req.recognitionLanguages.isEmpty { req.automaticallyDetectsLanguage = true }
                try? VNImageRequestHandler(cgImage: cg).perform([req])
                let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                if !lines.isEmpty {
                    chunks.append(images.count > 1 ? "— \(url.lastPathComponent) —\n" + lines.joined(separator: "\n")
                                                   : lines.joined(separator: "\n"))
                }
            }
            let text = chunks.joined(separator: "\n\n")
            DispatchQueue.main.async {
                guard !text.isEmpty else {
                    HUD.shared.show("No text found", symbol: "text.viewfinder"); return
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let name = images.count == 1 ? base(images[0]) + " (text)" : "Extracted text"
                // OCR result: always copied; the .txt goes to the shelf (Finder: next to the image).
                let out: URL
                if t == .beside {
                    let dir = images[0].deletingLastPathComponent()
                    var u = dir.appendingPathComponent(name).appendingPathExtension("txt"); var i = 2
                    while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\(name) \(i)").appendingPathExtension("txt"); i += 1 }
                    out = u
                } else {
                    out = store.uniqueURL(name: name, ext: "txt")
                }
                if (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil {
                    if t == .shelf { store.add(urls: [out], generated: true); ShelfController.shared.reveal() }
                }
                HUD.shared.show("Text copied · \(text.count) characters", symbol: "text.viewfinder")
            }
        }
    }
}
