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
        // One `DataCache` for the whole pipeline. The old code built it inside
        // `withDataCache(name:)` and then replaced it with a second instance on
        // the same directory — two index reads and dir scans at launch, and a
        // silent no-disk-cache pipeline when the second one failed.
        var config = ImagePipeline.Configuration.withDataCache(
            name: "mangaki.images",
            sizeLimit: 500 * 1024 * 1024            // 500 MB disk
        )
        // Decoded webtoon panels run 10–20 MB each, so a fixed 200 MB cap
        // pushed 3–4 GB devices into jetsam mid-chapter. Scale with RAM:
        // 1/10 of physical memory, capped at 200 MB.
        let imageCache = ImageCache()
        let ramBudget = Int(ProcessInfo.processInfo.physicalMemory / 10)
        imageCache.costLimit = min(200 * 1024 * 1024, ramBudget)
        imageCache.countLimit = 120
        config.imageCache = imageCache
        config.isProgressiveDecodingEnabled = true
        // Image requests carry a personal server's Basic header; keep it from
        // following a redirect to another host.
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
    /// Builds an ImageRequest for Nuke given page + viewport size.
    func imageRequest(viewportPixels: CGSize) -> ImageRequest? {
        let processors: [any ImageProcessing] = [
            ImageProcessors.Resize(size: viewportPixels, unit: .pixels, contentMode: .aspectFit)
        ]
        // The downloaded copy is authoritative only while it is actually on
        // disk. It disappears when the user deletes a download, when iOS
        // purges the container, or after a restore that brings the DB back
        // without the files (downloads are excluded from backup). Returning
        // the file request anyway made those pages render blank forever; the
        // remote URL is still valid, so fall back to it.
        if let local = localPath, FileManager.default.fileExists(atPath: local.path) {
            return ImageRequest(url: local, processors: processors)
        }
        if let remote = remoteURL {
            // Page-level headers (Basic auth for a personal server) sit on top
            // of whatever `MangakiImage` resolves for the host, so a page
            // re-read from the DB without persisted headers still renders.
            return MangakiImage.request(for: remote, additionalHeaders: headers, processors: processors)
        }
        return nil
    }
}

/// Builds Nuke requests with the per-host headers sources register at runtime
/// (Komga `Authorization`). Centralised here so
/// Browse/Library cards, the reader, and downloads all stay consistent.
enum MangakiImage {
    /// Default thumb-sized resizing for cover cards. ~117pt × 3x = 351px wide
    /// on iPhone Pro. Saves a lot of memory vs loading full-resolution covers.
    static let thumbnailProcessors: [any ImageProcessing] = [
        ImageProcessors.Resize(size: CGSize(width: 400, height: 600), unit: .pixels, contentMode: .aspectFill)
    ]

    private static let userAgent = "Mozilla/5.0 (iPhone) Mangaki/\(AppInfo.version)"

    /// Identity of a personal server endpoint. The port is part of the key:
    /// two Komga instances can share a host and differ only by port.
    private struct HostKey: Hashable, Sendable {
        let host: String
        let port: Int?
    }

    /// Per-endpoint request headers registered at runtime (the
    /// `Authorization` header of a personal Komga server). Credentials never go into the URL — that URL is
    /// persisted to SQLite, logged, and used as the Nuke cache key — so Nuke
    /// has to be handed the header separately.
    ///
    /// Guarded by a lock because sources register from whatever actor creates
    /// them while Nuke reads from its own queue.
    private static let registeredHeaders = OSAllocatedUnfairLock<[HostKey: [String: String]]>(
        initialState: [:]
    )

    /// Register extra headers for every image request to `host:port`.
    /// Re-registering replaces the previous set (password changed).
    static func registerHeaders(_ headers: [String: String], forHost host: String, port: Int?) {
        guard !headers.isEmpty, !host.isEmpty else { return }
        let key = HostKey(host: host.lowercased(), port: port)
        registeredHeaders.withLock { $0[key] = headers }
    }

    /// Drop the headers for `host:port` — used when a personal server is
    /// removed so a later server on the same endpoint can't inherit them.
    static func unregisterHeaders(forHost host: String, port: Int?) {
        let key = HostKey(host: host.lowercased(), port: port)
        registeredHeaders.withLock { $0[key] = nil }
    }

    static func request(for url: URL, processors: [any ImageProcessing] = []) -> ImageRequest {
        request(for: url, additionalHeaders: [:], processors: processors)
    }

    /// Same as `request(for:)` but merges per-page headers (e.g. the
    /// `Authorization` of the `PageDTO` that produced the URL) on top of the
    /// host-level ones.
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
        // `ImageRequest` keys the memory/disk cache by URL, not by headers, so
        // the credentials above stay out of the cache index. Do not embed them
        // in `url` instead.
        return ImageRequest(urlRequest: req, processors: processors)
    }

    /// Same as `request(for:)` but applies the standard thumbnail downsample
    /// — for cover cards in Library/Browse/search where full resolution is
    /// wasted.
    static func thumbnailRequest(for url: URL) -> ImageRequest {
        // Local covers are stored as absolute file URLs; the container path
        // moves on reinstall/restore.
        request(for: AppDirectories.rebase(url), processors: thumbnailProcessors)
    }

    /// Cover-DB string variant. Returns `nil` for nil/empty/unparsable URLs so
    /// `LazyImage` falls back to its placeholder.
    static func thumbnailRequest(for urlString: String?) -> ImageRequest? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return thumbnailRequest(for: url)
    }

    /// Headers registered for this exact host + port, plus a default
    /// `User-Agent` whenever any are set.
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
