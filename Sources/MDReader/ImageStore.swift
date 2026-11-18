import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct ImageAsset: Sendable {
    let data: Data
    let type: String
    let width: Int
    let height: Int
    var stale = false
    var fileExtension: String { UTType(type)?.preferredFilenameExtension ?? "img" }

    static func inspect(_ data: Data) throws -> ImageAsset {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw ImageFailure.invalid }
        guard Double(width) * Double(height) <= 40_000_000,
              Double(width) * Double(height) * Double(CGImageSourceGetCount(source)) <= 160_000_000 else {
            throw ImageFailure.pixels
        }
        return ImageAsset(data: data, type: type, width: width, height: height)
    }

    func thumbnail(maxPixels: Int = 1600) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ImageFailure.invalid }
        return image
    }
}

enum ImageFailure: LocalizedError {
    case invalid, tooLarge, pixels, scheme, http(Int)
    var errorDescription: String? {
        switch self {
        case .invalid: "图片格式不支持或文件已损坏"
        case .tooLarge: "图片超过 25 MB，无法加载"
        case .pixels: "图片分辨率或动画帧数过大"
        case .scheme: "仅支持本地文件及 HTTP/HTTPS 图片"
        case .http(let code): "图片服务器返回错误（\(code)）"
        }
    }
}

actor ImageStore {
    static let shared = ImageStore()
    static let maximumDownload = 25 * 1024 * 1024
    private let directory: URL
    private let session: URLSession
    private let capacity: Int
    private var generation = 0

    private struct Entry: Codable {
        var lastAccess: Date
        var expires: Date
        var etag: String?
        var modified: String?
        var mustRevalidate: Bool
    }

    init(directory: URL? = nil, session: URLSession? = nil, capacity: Int = 200 * 1024 * 1024) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.mdreader.app/Images", isDirectory: true)
        self.capacity = capacity
        if let session { self.session = session } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: config)
        }
    }

    private func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func file(_ key: String, _ ext: String) -> URL { directory.appendingPathComponent(key).appendingPathExtension(ext) }
    private func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(key, "data"))
        try? FileManager.default.removeItem(at: file(key, "json"))
    }
    private func metadata(_ key: String) -> Entry? {
        guard let data = try? Data(contentsOf: file(key, "json")) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }
    private func touch(_ key: String, _ entry: Entry) {
        var entry = entry
        entry.lastAccess = Date()
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: file(key, "json"), options: .atomic) }
    }
    private func isPrivate(_ url: URL) -> Bool {
        if url.user != nil || url.password != nil { return true }
        let names = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.map { $0.name.lowercased() } ?? []
        return names.contains { $0.contains("token") || $0.contains("signature") || $0.contains("credential") || $0 == "key" || $0 == "auth" }
    }

    func load(_ url: URL, force: Bool = false) async throws -> ImageAsset {
        if url.isFileURL {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maximumDownload else { throw ImageFailure.tooLarge }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= Self.maximumDownload else { throw ImageFailure.tooLarge }
            return try ImageAsset.inspect(data)
        }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { throw ImageFailure.scheme }
        let key = key(url)
        let startGeneration = generation
        let entry = isPrivate(url) ? nil : metadata(key)
        var cached: ImageAsset?
        if entry != nil, let data = try? Data(contentsOf: file(key, "data")) {
            cached = try? ImageAsset.inspect(data)
        }
        if entry != nil && cached == nil { remove(key) }
        if !force, let entry, entry.expires > Date(), let cached {
            touch(key, entry)
            return cached
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if cached != nil {
            if let etag = entry?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = entry?.modified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else { throw ImageFailure.invalid }
            guard response.statusCode == 304 || (200...299).contains(response.statusCode) else { throw ImageFailure.http(response.statusCode) }
            let control = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
            let directives = control.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let noStore = directives.contains("no-store") || directives.contains("private") || isPrivate(response.url ?? url) || isPrivate(url) || response.value(forHTTPHeaderField: "Set-Cookie") != nil
            let maxAge = directives.first { $0.hasPrefix("max-age=") }.flatMap { Double($0.dropFirst(8).replacingOccurrences(of: "\"", with: "")) }
            let age = Double(response.value(forHTTPHeaderField: "Age") ?? "0") ?? 0
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let expires = response.value(forHTTPHeaderField: "Expires").flatMap { formatter.date(from: $0) }
            let expiry = directives.contains("no-cache") ? Date.distantPast : maxAge.map { Date().addingTimeInterval(max(0, $0 - age)) } ?? expires ?? Date.distantPast
            let newEntry = Entry(lastAccess: Date(), expires: expiry,
                                 etag: response.value(forHTTPHeaderField: "ETag") ?? (response.statusCode == 304 ? entry?.etag : nil),
                                 modified: response.value(forHTTPHeaderField: "Last-Modified") ?? (response.statusCode == 304 ? entry?.modified : nil),
                                 mustRevalidate: directives.contains("must-revalidate") || directives.contains("no-cache") || (response.statusCode == 304 && entry?.mustRevalidate == true))
            let asset: ImageAsset
            if response.statusCode == 304, let cached { asset = cached } else {
                guard response.statusCode != 304 else { throw ImageFailure.invalid }
                guard response.expectedContentLength <= Self.maximumDownload else { throw ImageFailure.tooLarge }
                var data = Data()
                for try await byte in bytes {
                    if data.count % 65536 == 0 { try Task.checkCancellation() }
                    guard data.count < Self.maximumDownload else { throw ImageFailure.tooLarge }
                    data.append(byte)
                }
                asset = try ImageAsset.inspect(data)
            }
            try Task.checkCancellation()
            if generation == startGeneration {
                if noStore { remove(key) } else {
                    // Cache failure must not prevent reading a successfully downloaded image.
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    do {
                        try asset.data.write(to: file(key, "data"), options: .atomic)
                        try JSONEncoder().encode(newEntry).write(to: file(key, "json"), options: .atomic)
                        try trim()
                    } catch { remove(key) }
                }
            }
            return asset
        } catch {
            let code = (error as? URLError)?.code
            if !Task.isCancelled, !force, entry?.mustRevalidate == false,
               [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut, .cannotFindHost, .dnsLookupFailed].contains(code),
               var cached {
                if generation == startGeneration, let entry { touch(key, entry) }
                cached.stale = true
                return cached
            }
            throw error
        }
    }

    func size() throws -> Int {
        try cleanOrphans()
        return try files().reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    private func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
    }
    private func cleanOrphans() throws {
        for url in try files() {
            let key = url.deletingPathExtension().lastPathComponent
            if url.pathExtension == "data" {
                if metadata(key) == nil { remove(key) }
            } else if url.pathExtension == "json" {
                if !FileManager.default.fileExists(atPath: file(key, "data").path) { remove(key) }
            } else { try? FileManager.default.removeItem(at: url) }
        }
    }
    private func trim() throws {
        var total = try size()
        guard total > capacity else { return }
        let entries = try files().filter { $0.pathExtension == "json" }.compactMap { url -> (String, Entry)? in
            let key = url.deletingPathExtension().lastPathComponent
            return metadata(key).map { (key, $0) }
        }.sorted { $0.1.lastAccess < $1.1.lastAccess }
        for (key, _) in entries {
            total -= ((try? file(key, "data").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            total -= ((try? file(key, "json").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            remove(key)
            if total <= capacity * 4 / 5 { break }
        }
    }
    func clear() throws {
        generation += 1 // In-flight requests may display, but cannot repopulate a cleared cache.
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
}
