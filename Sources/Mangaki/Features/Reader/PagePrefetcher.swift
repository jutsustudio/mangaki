import Foundation
import Nuke

/// Wraps `Nuke.ImagePrefetcher` for chapter pages. Owners just call
/// `prefetch(pages:)` with whichever subset they want warmed; previous
/// prefetches stay alive until the prefetcher itself is deallocated, so the
/// reader gets continuous overlap as it scrolls.
@MainActor
final class PagePrefetcher {
    private let prefetcher: ImagePrefetcher

    init() {
        // Share the app's image pipeline so cache hits propagate between
        // proactive prefetches and the cells that actually display pages.
        self.prefetcher = ImagePrefetcher(
            pipeline: AppDependencies.shared.imageLoader.pipeline,
            destination: .diskCache,
            maxConcurrentRequestCount: 4
        )
    }

    /// Prefetch using the same `ImageRequest` shape the visible cell will
    /// later issue — Referer + UA headers attached for hot-link-protected
    /// CDNs, and matching `Resize`
    /// processors so the prefetched bytes land under the cell's cache key.
    ///
    /// `destination: .diskCache` stores the downloaded *data*, not a decoded
    /// image: the cell still decodes, but never hits the network again.
    func prefetch(pages: [PageDTO], viewportPixels: CGSize) {
        let requests = pages.compactMap { $0.imageRequest(viewportPixels: viewportPixels) }
        prefetch(requests: requests)
    }

    /// Prefetch pre-built requests — needed when each page has its own
    /// request size (webtoon panels differ in aspect ratio).
    func prefetch(requests: [ImageRequest]) {
        guard !requests.isEmpty else { return }
        prefetcher.startPrefetching(with: requests)
    }

    func stopAll() {
        prefetcher.stopPrefetching()
    }
}
