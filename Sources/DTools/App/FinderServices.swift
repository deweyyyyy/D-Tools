import AppKit

/// Finder right-click → Services → "D-Tools: …".
/// Image tools save their results next to the original files.
final class FinderServices: NSObject {
    static let shared = FinderServices()

    func register() {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    private func files(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func images(_ pb: NSPasteboard) -> [URL] { files(pb).filter(QuickActions.isImage) }

    private func beside(_ work: () -> Void) {
        QuickActions.target = .beside
        work()
        QuickActions.target = .shelf
    }

    @objc(serviceAddToShelf:userData:error:)
    func serviceAddToShelf(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let f = files(pb)
        guard !f.isEmpty else { return }
        ShelfStore.shared.add(urls: f)
        ShelfController.shared.reveal()
    }

    @objc(serviceFlexDrop:userData:error:)
    func serviceFlexDrop(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        FlexDropCenter.shared.send(files(pb))
    }

    @objc(serviceFlexDropOptions:userData:error:)
    func serviceFlexDropOptions(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        FlexDropCenter.shared.sendWithOptions(files(pb))
    }

    @objc(serviceCompress:userData:error:)
    func serviceCompress(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        beside { QuickActions.run("Compressing", i) { QuickActions.compress($0) } }
    }

    @objc(serviceJPG:userData:error:)
    func serviceJPG(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        beside { QuickActions.run("Converting", i) { QuickActions.convert($0, to: .jpeg, quality: 0.9) } }
    }

    @objc(servicePNG:userData:error:)
    func servicePNG(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        beside { QuickActions.run("Converting", i) { QuickActions.convert($0, to: .png, quality: 1) } }
    }

    @objc(serviceResize:userData:error:)
    func serviceResize(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        beside { QuickActions.run("Resizing", i) { QuickActions.resize($0, maxPixel: 1920) } }
    }

    @objc(servicePDF:userData:error:)
    func servicePDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        guard !i.isEmpty else { return }
        beside { QuickActions.makePDF(i) }
    }

    @objc(serviceOCR:userData:error:)
    func serviceOCR(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        guard !i.isEmpty else { return }
        beside { QuickActions.ocr(i) }
    }

    private func pdfs(_ pb: NSPasteboard) -> [URL] { files(pb).filter(QuickActions.isPDF) }

    @objc(serviceCompressPDF:userData:error:)
    func serviceCompressPDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let p = pdfs(pb)
        guard !p.isEmpty else { return }
        beside { QuickActions.compressPDF(p) }
    }

    @objc(servicePDFToImages:userData:error:)
    func servicePDFToImages(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let p = pdfs(pb)
        guard !p.isEmpty else { return }
        beside { QuickActions.pdfToImages(p, as: .png) }
    }

    @objc(servicePDFToJPG:userData:error:)
    func servicePDFToJPG(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let p = pdfs(pb)
        guard !p.isEmpty else { return }
        beside { QuickActions.pdfToImages(p, as: .jpeg) }
    }

    @objc(serviceZip:userData:error:)
    func serviceZip(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let f = files(pb)
        guard !f.isEmpty else { return }
        beside { QuickActions.zip(f) }
    }

    // MARK: New tools

    private func videos(_ pb: NSPasteboard) -> [URL] { files(pb).filter(VideoTools.isVideo) }

    @objc(serviceTranslate:userData:error:)
    func serviceTranslate(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let f = files(pb).filter(QuickActions.isText)
        if !f.isEmpty { beside { QuickActions.translate(f) } }
    }

    @objc(serviceRemoveBG:userData:error:)
    func serviceRemoveBG(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let i = images(pb)
        beside { QuickActions.run("Removing background from", i) { QuickActions.removeBackground($0) } }
    }

    @objc(serviceMergePDF:userData:error:)
    func serviceMergePDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let f = files(pb).filter { QuickActions.isPDF($0) || QuickActions.isImage($0) }
        beside { QuickActions.mergePDFs(f) }
    }

    @objc(serviceSplitPDF:userData:error:)
    func serviceSplitPDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let p = pdfs(pb)
        if !p.isEmpty { beside { QuickActions.splitPDF(p) } }
    }

    @objc(serviceExtractPages:userData:error:)
    func serviceExtractPages(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let p = pdfs(pb).first else { return }
        beside { QuickActions.extractPages(p) }
    }

    @objc(serviceRotatePDF:userData:error:)
    func serviceRotatePDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let p = pdfs(pb)
        if !p.isEmpty { beside { QuickActions.rotatePDFs(p, degrees: 90) } }
    }

    @objc(serviceCompressVideo:userData:error:)
    func serviceCompressVideo(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let v = videos(pb)
        beside { VideoTools.compress(v) }
    }

    @objc(serviceVideoMP4:userData:error:)
    func serviceVideoMP4(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let v = videos(pb)
        beside { VideoTools.toMP4(v) }
    }

    @objc(serviceVideoGIF:userData:error:)
    func serviceVideoGIF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let v = videos(pb)
        beside { VideoTools.toGIF(v) }
    }

    @objc(serviceVideoAudio:userData:error:)
    func serviceVideoAudio(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let v = videos(pb)
        beside { VideoTools.extractAudio(v) }
    }

    @objc(serviceTrimVideo:userData:error:)
    func serviceTrimVideo(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let v = videos(pb).first else { return }
        beside { VideoTools.trim(v) }
    }

    @objc(serviceRename:userData:error:)
    func serviceRename(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let f = files(pb)
        if !f.isEmpty { beside { QuickActions.bulkRename(f) } }
    }
}
