import Foundation
import Nuke

/// Previous prefetches stay alive until the prefetcher is deallocated, so the
/// reader gets continuous overlap as it scrolls.
@MainActor
final class PagePrefetcher {
    private let prefetcher: ImagePrefetcher

    init() {
        // Shared pipeline: prefetched data is a cache hit for the cells that display pages.
        self.prefetcher = ImagePrefetcher(
            pipeline: AppDependencies.shared.imageLoader.pipeline,
            destination: .diskCache,
            maxConcurrentRequestCount: 4
        )
    }

    /// Uses the same `ImageRequest` the visible cell will issue (headers, `Resize` processors)
    /// so the prefetched bytes land under the cell's cache key. `.diskCache` stores
    /// data, not a decoded image: the cell still decodes but never hits the network.
    func prefetch(pages: [PageDTO], viewportPixels: CGSize) {
        let requests = pages.compactMap { $0.imageRequest(viewportPixels: viewportPixels) }
        prefetch(requests: requests)
    }

    /// For callers whose pages need per-page request sizes (webtoon panels differ in aspect ratio).
    func prefetch(requests: [ImageRequest]) {
        guard !requests.isEmpty else { return }
        prefetcher.startPrefetching(with: requests)
    }

    func stopAll() {
        prefetcher.stopPrefetching()
    }
}
