import AppKit
import AVFoundation
import AVKit
import ImageIO
import UniformTypeIdentifiers

/// Screen recordings & clips: compress, convert to MP4, GIF, extract audio, trim (AVFoundation, nothing to install).
enum VideoTools {
    static func isVideo(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }

    private static func base(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent }

    // MARK: Export helper

    private static func export(_ url: URL, preset: String, type: AVFileType, ext: String, suffix: String,
                               range: CMTimeRange? = nil, _ t: QuickActions.Target,
                               completion: @escaping (URL?) -> Void) {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { completion(nil); return }
        let out = QuickActions.outputURL(base(url) + suffix, ext, near: url, t)
        session.outputURL = out
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        if let range { session.timeRange = range }
        session.exportAsynchronously {
            let ok = session.status == .completed
            if !ok { try? FileManager.default.removeItem(at: out) }
            DispatchQueue.main.async { completion(ok ? out : nil) }
        }
    }

    private static func batch(_ urls: [URL], verb: String, done: String, symbol: String,
                              _ each: @escaping (URL, QuickActions.Target, @escaping (URL?) -> Void) -> Void) {
        let t = QuickActions.target
        let videos = urls.filter(isVideo)
        guard !videos.isEmpty else { HUD.shared.show("Pick a video file", symbol: "film"); return }
        HUD.shared.show("\(verb) \(videos.count) video\(videos.count == 1 ? "" : "s")…", spinning: true)
        var outs: [URL] = []
        var remaining = videos
        func next() {
            guard !remaining.isEmpty else {
                if outs.isEmpty { HUD.shared.show("Couldn’t process that video", symbol: "exclamationmark.triangle.fill") }
                else { QuickActions.deliver(outs, t, message: done, symbol: symbol) }
                return
            }
            let v = remaining.removeFirst()
            each(v, t) { out in
                if let out { outs.append(out) }
                next()
            }
        }
        next()
    }

    private static func sizeText(_ urls: [URL]) -> String {
        let b = urls.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    // MARK: Actions

    /// 720p H.264 MP4: small, and plays everywhere (LINE, Messages, Discord).
    static func compress(_ urls: [URL], preset: String = AVAssetExportPreset1280x720, label: String = "720p") {
        let before = sizeText(urls.filter(isVideo))
        batch(urls, verb: "Compressing", done: "Video compressed (was \(before)) · added to shelf", symbol: "film.stack") { u, t, done in
            export(u, preset: preset, type: .mp4, ext: "mp4", suffix: " (\(label))", t, completion: done)
        }
    }

    static func toMP4(_ urls: [URL]) {
        batch(urls, verb: "Converting", done: "MP4 added to shelf", symbol: "film") { u, t, done in
            export(u, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: "", t, completion: done)
        }
    }

    static func extractAudio(_ urls: [URL]) {
        batch(urls, verb: "Extracting audio from", done: "Audio (.m4a) added to shelf", symbol: "waveform") { u, t, done in
            export(u, preset: AVAssetExportPresetAppleM4A, type: .m4a, ext: "m4a", suffix: " (audio)", t, completion: done)
        }
    }

    /// Animated GIF: 12 fps, 480 px wide, first 20 s.
    static func toGIF(_ urls: [URL], fps: Double = 12, width: CGFloat = 480, maxSeconds: Double = 20) {
        batch(urls, verb: "Making GIF from", done: "GIF added to shelf", symbol: "photo.stack") { u, t, done in
            Task {
                let asset = AVURLAsset(url: u)
                let duration = (try? await asset.load(.duration).seconds) ?? 0
                let length = min(duration, maxSeconds)
                guard length > 0 else { await MainActor.run { done(nil) }; return }
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: width, height: width * 4)
                gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
                gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
                let count = Int(length * fps)
                let out = QuickActions.outputURL(base(u), "gif", near: u, t)
                guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil) else {
                    await MainActor.run { done(nil) }; return
                }
                CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
                let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / fps]] as CFDictionary
                for i in 0..<count {
                    let time = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
                    if let img = try? await gen.image(at: time).image {
                        CGImageDestinationAddImage(dest, img, frameProps)
                    }
                }
                let ok = CGImageDestinationFinalize(dest)
                await MainActor.run { done(ok ? out : nil) }
            }
        }
    }

    // MARK: Trim (QuickTime-style trimmer)

    private static var trimWindows: [NSWindow] = []

    static func trim(_ url: URL) {
        guard isVideo(url) else { return }
        let t = QuickActions.target
        let player = AVPlayer(url: url)
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 760, height: 460))
        view.player = player
        view.controlsStyle = .inline
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Trim “\(url.lastPathComponent)”"
        w.contentView = view
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        trimWindows.append(w)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)

        func begin(_ attempts: Int) {
            guard view.canBeginTrimming else {
                if attempts < 30 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { begin(attempts + 1) } }
                return
            }
            view.beginTrimming { result in
                defer {
                    w.close()
                    trimWindows.removeAll { $0 === w }
                }
                guard result == .okButton, let item = player.currentItem else { return }
                let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero
                let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime : item.duration
                let range = CMTimeRange(start: start, end: end)
                let isMP4 = ["mp4", "m4v"].contains(url.pathExtension.lowercased())
                HUD.shared.show("Trimming…", spinning: true)
                // Passthrough = no re-encoding: instant and lossless.
                export(url, preset: AVAssetExportPresetPassthrough, type: isMP4 ? .mp4 : .mov,
                       ext: isMP4 ? "mp4" : "mov", suffix: " (trimmed)", range: range, t) { out in
                    if let out { QuickActions.deliver([out], t, message: "Trimmed clip added to shelf", symbol: "scissors") }
                    else { HUD.shared.show("Couldn’t trim that video", symbol: "exclamationmark.triangle.fill") }
                }
            }
        }
        begin(0)
    }
}
