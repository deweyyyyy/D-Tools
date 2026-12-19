import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

// MARK: - Model

public struct FlexDropResult: Codable, Identifiable, Equatable {
    public var id: String { pin }
    public let pin: String
    public let link: String
    public let fileName: String
    public let date: Date
    public var ttl: String? = nil          // "1h" | "1d" | "7d"
    public var burn: Bool? = nil
    public var hasPassword: Bool? = nil
    public var downloadedAt: Date? = nil
    public var gone: Bool? = nil

    public init(pin: String, link: String, fileName: String, date: Date, ttl: String? = nil, burn: Bool? = nil, hasPassword: Bool? = nil) {
        self.pin = pin; self.link = link; self.fileName = fileName; self.date = date
        self.ttl = ttl; self.burn = burn; self.hasPassword = hasPassword
    }

    public var expiresAt: Date {
        let secs: TimeInterval = ["1h": 3600, "1d": 86400][ttl ?? "7d"] ?? 604800
        return date.addingTimeInterval(secs)
    }
}

public struct FlexDropOptions {
    public var ttl: String
    public var burn: Bool
    public var password: String
    public var onePin: Bool
    public init(ttl: String, burn: Bool, password: String, onePin: Bool) {
        self.ttl = ttl; self.burn = burn; self.password = password; self.onePin = onePin
    }
}

/// Talks to drop.deweysworld.app (the FlexDrop worker in MU FlexLab/flexlab-code).
///  • /cloud-upload       multipart, ≤25 MB per file, ≤10 files; ttl, burnAfterRead, password, batchMode
///  • /chunked-*          resumable path for single files 25–200 MB
///  • /shortcuts-upload   fallback when the server wants a human check (no options)
///  • /cloud-meta/{pin}, /{pin}, /download/{id}   receiving
public final class FlexDropAPI: NSObject, URLSessionTaskDelegate {
    public override init() { super.init() }
    public static let base = URL(string: "https://drop.deweysworld.app")!
    public static let singleLimit: Int64 = 25 * 1024 * 1024
    public static let chunkedLimit: Int64 = 200 * 1024 * 1024          // guests, one cloud file
    public static let signedInLimit: Int64 = 500 * 1024 * 1024         // signed in with Google
    /// Supplies a Firebase ID token when the user is signed in with Google (sent on /chunked-init).
    public static var authToken: (() async -> String?)?
    public static let chunkSize = 6 * 1024 * 1024

    public enum APIError: LocalizedError {
        case message(String), needsVerification
        public var errorDescription: String? {
            switch self {
            case .message(let m): return m
            case .needsVerification: return "FlexDrop asked for a quick human check."
            }
        }
    }

    private var progress: ((Int64) -> Void)?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    public static var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: "flexDeviceId") { return id }
        let id = String(Int.random(in: 100000...999999))
        UserDefaults.standard.set(id, forKey: "flexDeviceId")
        return id
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress?(bytesSent)
    }

    // MARK: Multipart helpers

    private func multipartFile(fields: [String: String], files: [URL]) throws -> (URL, String) {
        let boundary = "DTools-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("flexdrop-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: body.path, contents: nil)
        let out = try FileHandle(forWritingTo: body)
        func w(_ s: String) { out.write(s.data(using: .utf8)!) }
        for (k, v) in fields {
            w("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        for f in files {
            let name = f.lastPathComponent.replacingOccurrences(of: "\"", with: "'")
            let mime = UTType(filenameExtension: f.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            w("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(mime)\r\n\r\n")
            let input = try FileHandle(forReadingFrom: f)
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { out.write(chunk) }
            try input.close()
            w("\r\n")
        }
        w("--\(boundary)--\r\n")
        try out.close()
        return (body, boundary)
    }

    private func check(_ data: Data, _ response: URLResponse) throws -> [String: Any] {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        if status == 403 && text.contains("Verification") { throw APIError.needsVerification }
        guard (200..<300).contains(status) else {
            if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let e = j["error"] as? String {
                throw APIError.message(e)
            }
            throw APIError.message(text.isEmpty ? "FlexDrop error \(status)" : text)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.message("FlexDrop sent an unexpected reply.")
        }
        return json
    }

    // MARK: Upload

    /// Uploads small files in one request. Returns one result per PIN.
    public func cloudUpload(_ files: [URL], options o: FlexDropOptions, onBytes: @escaping (Int64) -> Void) async throws -> [FlexDropResult] {
        let fields = ["ttl": o.ttl, "burnAfterRead": o.burn ? "1" : "", "batchMode": (o.onePin && files.count > 1) ? "1" : "",
                      "password": o.password, "customPin": "", "deviceId": Self.deviceId, "turnstileToken": ""]
        let (body, boundary) = try multipartFile(fields: fields, files: files)
        defer { try? FileManager.default.removeItem(at: body) }
        var req = URLRequest(url: Self.base.appendingPathComponent("cloud-upload"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        progress = onBytes
        let (data, resp) = try await session.upload(for: req, fromFile: body)
        progress = nil
        let json = try check(data, resp)
        let meta = { (pin: String, link: String, name: String) in
            FlexDropResult(pin: pin, link: link, fileName: name, date: Date(), ttl: o.ttl, burn: o.burn, hasPassword: !o.password.isEmpty)
        }
        if json["isBatch"] as? Bool == true, let id = json["id"] as? String {
            return [meta(id, json["link"] as? String ?? "\(Self.base)/\(id)", "\(files.count) files")]
        }
        if let items = json["items"] as? [[String: Any]], !items.isEmpty {
            return items.compactMap { i in
                guard let id = i["id"] as? String else { return nil }
                return meta(id, i["link"] as? String ?? "\(Self.base)/\(id)", i["filename"] as? String ?? "File")
            }
        }
        guard let id = json["id"] as? String else { throw APIError.message("FlexDrop sent an unexpected reply.") }
        return [meta(id, json["link"] as? String ?? "\(Self.base)/\(id)", files.first?.lastPathComponent ?? "File")]
    }

    /// Uploads a text snippet (shared from Safari, Notes…).
    public func uploadText(_ text: String, options o: FlexDropOptions) async throws -> FlexDropResult {
        let fields = ["text": text, "ttl": o.ttl, "burnAfterRead": o.burn ? "1" : "", "password": o.password,
                      "customPin": "", "deviceId": Self.deviceId, "turnstileToken": ""]
        let (body, boundary) = try multipartFile(fields: fields, files: [])
        defer { try? FileManager.default.removeItem(at: body) }
        var req = URLRequest(url: Self.base.appendingPathComponent("cloud-upload"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await session.upload(for: req, fromFile: body)
        let json = try check(data, resp)
        guard let id = json["id"] as? String else { throw APIError.message("FlexDrop sent an unexpected reply.") }
        return FlexDropResult(pin: id, link: json["link"] as? String ?? "\(Self.base)/\(id)", fileName: "Text snippet",
                              date: Date(), ttl: o.ttl, burn: o.burn, hasPassword: !o.password.isEmpty)
    }

    /// Fallback with no options (server wanted a CAPTCHA for /cloud-upload).
    public func shortcutsUpload(_ file: URL, onBytes: @escaping (Int64) -> Void) async throws -> FlexDropResult {
        let (body, boundary) = try multipartFile(fields: [:], files: [file])
        defer { try? FileManager.default.removeItem(at: body) }
        var req = URLRequest(url: Self.base.appendingPathComponent("shortcuts-upload"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        progress = onBytes
        let (data, resp) = try await session.upload(for: req, fromFile: body)
        progress = nil
        let json = try check(data, resp)
        guard let id = json["id"] as? String else { throw APIError.message("FlexDrop sent an unexpected reply.") }
        return FlexDropResult(pin: id, link: json["link"] as? String ?? "\(Self.base)/\(id)",
                              fileName: file.lastPathComponent, date: Date(), ttl: "7d", burn: false, hasPassword: false)
    }

    /// Large single file (25–200 MB) via R2 multipart.
    public func chunkedUpload(_ file: URL, options o: FlexDropOptions, onBytes: @escaping (Int64) -> Void) async throws -> FlexDropResult {
        let done = try await chunkedCore(file, ttl: o.ttl, purpose: "cloud", complete: [
            "burnAfterRead": o.burn, "ttl": o.ttl, "customPin": "", "password": o.password, "deviceId": Self.deviceId
        ], onBytes: onBytes)
        guard let id = done["id"] as? String else { throw APIError.message("FlexDrop sent an unexpected reply.") }
        return FlexDropResult(pin: id, link: done["link"] as? String ?? "\(Self.base)/\(id)", fileName: file.lastPathComponent,
                              date: Date(), ttl: o.ttl, burn: o.burn, hasPassword: !o.password.isEmpty)
    }

    /// R2 multipart upload shared by cloud PINs and device sends (`purpose` is fixed at init).
    private func chunkedCore(_ file: URL, ttl: String, purpose: String, complete extra: [String: Any],
                             onBytes: @escaping (Int64) -> Void) async throws -> [String: Any] {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let bearer = await Self.authToken?()
        func post(_ path: String, json: [String: Any]) async throws -> [String: Any] {
            var req = URLRequest(url: Self.base.appendingPathComponent(path))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            let (d, r) = try await session.data(for: req)
            return try check(d, r)
        }
        let initRes = try await post("chunked-init", json: ["filename": file.lastPathComponent, "type": mime, "size": size,
                                                           "ttl": ttl, "purpose": purpose, "turnstileToken": "", "deviceId": Self.deviceId])
        guard let key = initRes["key"] as? String, let uploadId = initRes["uploadId"] as? String else {
            throw APIError.message("FlexDrop couldn’t start the upload.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var parts: [[String: Any]] = []
        var partNumber = 1
        while let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            var comps = URLComponents(url: Self.base.appendingPathComponent("chunked-part"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [.init(name: "key", value: key), .init(name: "uploadId", value: uploadId),
                                .init(name: "partNumber", value: String(partNumber))]
            var req = URLRequest(url: comps.url!)
            req.httpMethod = "POST"
            progress = onBytes
            let (d, r) = try await session.upload(for: req, from: chunk)
            progress = nil
            let j = try check(d, r)
            parts.append(["partNumber": j["partNumber"] as? Int ?? partNumber, "etag": j["etag"] as? String ?? ""])
            partNumber += 1
        }
        var body: [String: Any] = ["key": key, "uploadId": uploadId, "parts": parts, "filename": file.lastPathComponent, "type": mime]
        for (k, v) in extra { body[k] = v }
        return try await post("chunked-complete", json: body)
    }

    // MARK: Device sends (P2P: upload, then queue at requestQueue/<id>)

    /// One file (or text) stored for a device. `fileId` is downloadable at /download/<fileId>.
    public struct DeviceItem {
        public let fileId: String, filename: String, isText: Bool, isBatch: Bool
    }

    /// Uploads files for a device send. ≤25 MB files go in one request (several become one batch);
    /// bigger files use the chunked path, which allows up to 500 MB when signed in.
    public func deviceUpload(_ files: [URL], senderName: String, senderId: String, targetIds: [String],
                             onBytes: @escaping (Int64) -> Void) async throws -> [DeviceItem] {
        let sizes = files.map { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let small = zip(files, sizes).filter { $0.1 <= Self.singleLimit }.map(\.0)
        let large = zip(files, sizes).filter { $0.1 > Self.singleLimit }.map(\.0)
        var out: [DeviceItem] = []
        var i = 0
        while i < small.count {
            let batch = Array(small[i..<min(i + 10, small.count)])
            i += 10
            let fields = ["targetIds": targetIds.joined(separator: ","), "senderName": senderName, "senderId": senderId,
                          "batchMode": batch.count > 1 ? "1" : "", "ttl": "7d", "turnstileToken": ""]
            let (body, boundary) = try multipartFile(fields: fields, files: batch)
            defer { try? FileManager.default.removeItem(at: body) }
            var req = URLRequest(url: Self.base.appendingPathComponent("p2p-upload"))
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            progress = onBytes
            let (d, r) = try await session.upload(for: req, fromFile: body)
            progress = nil
            let j = try check(d, r)
            if j["isBatch"] as? Bool == true, let id = j["fileId"] as? String {
                out.append(DeviceItem(fileId: id, filename: j["filename"] as? String ?? "\(batch.count) files", isText: false, isBatch: true))
            } else {
                for it in j["items"] as? [[String: Any]] ?? [] {
                    guard let id = it["fileId"] as? String else { continue }
                    out.append(DeviceItem(fileId: id, filename: it["filename"] as? String ?? "file", isText: false, isBatch: false))
                }
            }
        }
        for f in large {
            let j = try await chunkedCore(f, ttl: "7d", purpose: "p2p", complete: [
                "targetIds": targetIds.joined(separator: ","), "senderName": senderName, "senderId": senderId, "deviceId": Self.deviceId
            ], onBytes: onBytes)
            guard let id = j["fileId"] as? String else { throw APIError.message("FlexDrop sent an unexpected reply.") }
            out.append(DeviceItem(fileId: id, filename: j["filename"] as? String ?? f.lastPathComponent, isText: false, isBatch: false))
        }
        return out
    }

    public func delete(pin: String) {
        let boundary = "DTools-\(UUID().uuidString)"
        var req = URLRequest(url: Self.base.appendingPathComponent("cloud-delete"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = "--\(boundary)\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n\(pin)\r\n--\(boundary)--\r\n".data(using: .utf8)
        session.dataTask(with: req).resume()
    }

    // MARK: Receive

    public enum DownloadStatus { case waiting, downloaded(Date), gone, unknown }

    /// Has someone downloaded this PIN yet? (Uses /cloud-meta, which isn't rate-limited.)
    public func downloadStatus(pin: String) async -> DownloadStatus {
        guard let (d, r) = try? await session.data(from: Self.base.appendingPathComponent("cloud-meta/\(pin)")) else { return .unknown }
        if (r as? HTTPURLResponse)?.statusCode == 404 { return .gone }
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return .unknown }
        if j["found"] as? Bool == false { return .gone }
        if j["passwordProtected"] as? Bool == true { return .unknown }
        if let ms = j["downloadedAt"] as? Double { return .downloaded(Date(timeIntervalSince1970: ms / 1000)) }
        return .waiting
    }

    public enum Meta {
        case notFound, needsPassword
        case single(filename: String)
        case batch([(id: String, filename: String)])
    }

    public func meta(pin: String, password: String?) async throws -> Meta {
        var comps = URLComponents(url: Self.base.appendingPathComponent("cloud-meta/\(pin)"), resolvingAgainstBaseURL: false)!
        if let password { comps.queryItems = [.init(name: "pw", value: password)] }
        let (d, r) = try await session.data(from: comps.url!)
        if (r as? HTTPURLResponse)?.statusCode == 404 { return .notFound }
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], j["found"] as? Bool == true else { return .notFound }
        if j["passwordProtected"] as? Bool == true { return .needsPassword }
        if j["isBatch"] as? Bool == true {
            let items = (j["items"] as? [[String: Any]] ?? []).compactMap { i -> (String, String)? in
                guard let id = i["id"] as? String else { return nil }
                return (id, i["filename"] as? String ?? "file")
            }
            return .batch(items.map { (id: $0.0, filename: $0.1) })
        }
        return .single(filename: j["filename"] as? String ?? "download")
    }

    public func download(_ path: String, password: String?, saveAs name: String, into dir: URL) async throws -> URL {
        var comps = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        var q = [URLQueryItem(name: "device", value: Self.deviceId)]
        if let password { q.append(.init(name: "pw", value: password)) }
        comps.queryItems = q
        let (tmp, resp) = try await session.download(from: comps.url!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError.message("Download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        var dest = dir.appendingPathComponent(safe)
        var i = 2
        let stem = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)")
            i += 1
        }
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }
}

// MARK: - QR

public enum QR {
    public static func image(for text: String, size: CGFloat = 600) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scale = size / out.extent.width
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

