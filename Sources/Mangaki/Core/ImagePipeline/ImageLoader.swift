import Foundation
import UIKit
import Nuke
import os
import os.log

@MainActor
final class ImageLoader {
    private static let log = Logger.mangaki("images")

    let pipeline: ImagePipeline

    init() {
        // One `DataCache` for the whole pipeline; a second instance on the same directory
        // means double index reads at launch and no disk cache if it fails.
        var config = ImagePipeline.Configuration.withDataCache(
            name: "mangaki.images",
            sizeLimit: 500 * 1024 * 1024            // 500 MB disk
        )
        // Decoded webtoon panels run 10–20 MB each; a fixed 200 MB cap pushes 3–4 GB
        // devices into jetsam mid-chapter. Use 1/10 of physical memory, capped at 200 MB.
        let imageCache = ImageCache()
        let ramBudget = Int(ProcessInfo.processInfo.physicalMemory / 10)
        imageCache.costLimit = min(200 * 1024 * 1024, ramBudget)
        imageCache.countLimit = 120
        config.imageCache = imageCache
        config.isProgressiveDecodingEnabled = true
        // Requests carry a personal server's Basic header; don't follow it to another host.
        (config.dataLoader as? DataLoader)?.delegate = RedirectAuthGuard.shared
        if config.dataCache == nil {
            Self.log.error("disk image cache unavailable — covers and pages will hit the network on every launch")
        }
        self.pipeline = ImagePipeline(configuration: config)
    }

    func clearCaches() {
        if let cache = pipeline.configuration.imageCache as? ImageCache { cache.removeAll() }
        pipeline.configuration.dataCache?.removeAll()
    }
}

extension PageDTO {
    func imageRequest(viewportPixels: CGSize) -> ImageRequest? {
        let processors: [any ImageProcessing] = [
            ImageProcessors.Resize(size: viewportPixels, unit: .pixels, contentMode: .aspectFit)
        ]
        // The local copy counts only while it exists: it vanishes when the user deletes a
        // download, iOS purges the container, or a restore brings back the DB without the
        // files (downloads are excluded from backup). Otherwise fall back to the remote URL.
        if let local = localPath, FileManager.default.fileExists(atPath: local.path) {
            return ImageRequest(url: local, processors: processors)
        }
        if let remote = remoteURL {
            // Page headers layer on the host-level ones, so a page re-read from the DB
            // without persisted headers still authenticates.
            return MangakiImage.request(for: remote, additionalHeaders: headers, processors: processors)
        }
        return nil
    }
}

/// Builds Nuke requests with the per-host headers sources register at runtime
/// (Komga `Authorization`).
enum MangakiImage {
    /// Cover-card size: ~117pt × 3x = 351px wide on iPhone Pro.
    static let thumbnailProcessors: [any ImageProcessing] = [
        ImageProcessors.Resize(size: CGSize(width: 400, height: 600), unit: .pixels, contentMode: .aspectFill)
    ]

    private static let userAgent = "Mozilla/5.0 (iPhone) Mangaki/\(AppInfo.version)"

    /// The port is part of the key: two Komga instances can differ only by port.
    private struct HostKey: Hashable, Sendable {
        let host: String
        let port: Int?
    }

    /// Per-endpoint headers (a personal Komga server's `Authorization`). Credentials never
    /// go into the URL — it is persisted to SQLite, logged and used as the Nuke cache key.
    /// Locked because sources register from any actor while Nuke reads on its own queue.
    private static let registeredHeaders = OSAllocatedUnfairLock<[HostKey: [String: String]]>(
        initialState: [:]
    )

    /// Re-registering replaces the previous set (password changed).
    static func registerHeaders(_ headers: [String: String], forHost host: String, port: Int?) {
        guard !headers.isEmpty, !host.isEmpty else { return }
        let key = HostKey(host: host.lowercased(), port: port)
        registeredHeaders.withLock { $0[key] = headers }
    }

    /// Called when a personal server is removed so a later one on the same endpoint
    /// can't inherit its headers.
    static func unregisterHeaders(forHost host: String, port: Int?) {
        let key = HostKey(host: host.lowercased(), port: port)
        registeredHeaders.withLock { $0[key] = nil }
    }

    static func request(for url: URL, processors: [any ImageProcessing] = []) -> ImageRequest {
        request(for: url, additionalHeaders: [:], processors: processors)
    }

    static func request(
        for url: URL,
        additionalHeaders: [String: String],
        processors: [any ImageProcessing] = []
    ) -> ImageRequest {
        var resolved = headers(for: url)
        // Page headers win: they were minted for this exact resource.
        for (key, value) in additionalHeaders { resolved[key] = value }
        guard !resolved.isEmpty else {
            return ImageRequest(url: url, processors: processors)
        }
        var req = URLRequest(url: url)
        for (key, value) in resolved { req.setValue(value, forHTTPHeaderField: key) }
        // Nuke keys its caches by URL, not headers, so credentials stay out of the index.
        // Never embed them in `url`.
        return ImageRequest(urlRequest: req, processors: processors)
    }

    static func thumbnailRequest(for url: URL) -> ImageRequest {
        // Local covers are stored as absolute file URLs; the container path
        // moves on reinstall/restore.
        request(for: AppDirectories.rebase(url), processors: thumbnailProcessors)
    }

    /// `nil` for nil/empty/unparsable URLs so `LazyImage` shows its placeholder.
    static func thumbnailRequest(for urlString: String?) -> ImageRequest? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return thumbnailRequest(for: url)
    }

    /// Headers for this exact host + port, plus a default `User-Agent` whenever any are set.
    private static func headers(for url: URL) -> [String: String] {
        var headers: [String: String] = [:]
        guard let host = url.host?.lowercased(), !host.isEmpty else { return headers }
        let key = HostKey(host: host, port: url.port)
        if let registered = registeredHeaders.withLock({ $0[key] }) {
            headers.merge(registered) { _, new in new }
        }
        if !headers.isEmpty {
            headers["User-Agent"] = headers["User-Agent"] ?? userAgent
        }
        return headers
    }
}
