import Foundation
import ZIPFoundation
import UniformTypeIdentifiers
import CoreGraphics
import ImageIO
import UIKit

final class LocalSource: MangaSource, LocalImporting, @unchecked Sendable {
    let id = SourceID.localRawValue
    var displayName: String { String(localized: "Local files") }
    let supportsAuth = false

    private let fileManager = FileManager.default

    private var rootDirectory: URL {
        get throws { try AppDirectories.url(AppDirectories.localImports, excludeFromBackup: true) }
    }

    // MARK: - Import API (used by Files.app import flow)

    func importFile(at url: URL) async throws -> MangaSummary {
        // Unzipping a 500 MB CBZ or rendering a 300-page PDF is seconds of
        // synchronous CPU/IO. Running it on the cooperative pool stalls every
        // other async task (image decoding, DB, UI work).
        try await Task.detached(priority: .utility) {
            try self.importFileSync(at: url)
        }.value
    }

    private func importFileSync(at url: URL) throws -> MangaSummary {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "cbz", "zip":
            return try importCBZ(at: url)
        case "cbr", "rar":
            throw SourceError.fileCorrupted(reason: String(localized: "CBR is not supported yet. Please convert to CBZ."))
        case "epub":
            return try importEPUB(at: url)
        case "pdf":
            return try importPDF(at: url)
        default:
            throw SourceError.fileCorrupted(reason: String(localized: "Unknown format: .\(ext)"))
        }
    }

    private func importCBZ(at sourceURL: URL) throws -> MangaSummary {
        try withNewMangaDirectory { remoteID, mangaDir, chapterDir in
            let archive = try Archive(url: sourceURL, accessMode: .read)
            let imagePaths = imagePaths(in: archive).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }

            // Generated names instead of `lastPathComponent`: `chapter1/01.jpg`
            // and `chapter2/01.jpg` used to both become `01.jpg`, so the second
            // extract overwrote the first and the manifest listed a page twice.
            var extractedImages: [String] = []
            for (index, path) in imagePaths.enumerated() {
                guard let entry = archive[path] else { continue }
                let ext = (path as NSString).pathExtension
                let fileName = String(format: "%04d.%@", index + 1, ext)
                let dest = chapterDir.appendingPathComponent(fileName)
                _ = try archive.extract(entry, to: dest)
                extractedImages.append(fileName)
            }

            guard !extractedImages.isEmpty else {
                throw SourceError.fileCorrupted(reason: String(localized: "Archive contains no images"))
            }

            return try makeSummary(
                title: sourceURL.deletingPathExtension().lastPathComponent,
                remoteID: remoteID,
                mangaDir: mangaDir,
                chapterDir: chapterDir,
                pages: extractedImages
            )
        }
    }

    private func importEPUB(at sourceURL: URL) throws -> MangaSummary {
        try withNewMangaDirectory { remoteID, mangaDir, chapterDir in
            // EPUB import — simplified: treat as one chapter, extract images from OEBPS folder.
            // Full EPUB navigation (OPF parsing, NCX/NAV) is not implemented yet.

            let archive = try Archive(url: sourceURL, accessMode: .read)
            var extractedImages: [String] = []
            var counter = 0
            for entry in archive {
                let lower = entry.path.lowercased()
                guard lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp") else { continue }
                counter += 1
                let ext = (entry.path as NSString).pathExtension
                let fileName = String(format: "%04d.%@", counter, ext)
                let dest = chapterDir.appendingPathComponent(fileName)
                _ = try archive.extract(entry, to: dest)
                extractedImages.append(fileName)
            }

            guard !extractedImages.isEmpty else {
                throw SourceError.fileCorrupted(reason: String(localized: "EPUB contains no images"))
            }

            return try makeSummary(
                title: sourceURL.deletingPathExtension().lastPathComponent,
                remoteID: remoteID,
                mangaDir: mangaDir,
                chapterDir: chapterDir,
                pages: extractedImages
            )
        }
    }

    private func importPDF(at sourceURL: URL) throws -> MangaSummary {
        try withNewMangaDirectory { remoteID, mangaDir, chapterDir in
            // Render each PDF page to PNG at import time.

            guard let pdfDoc = CGPDFDocument(sourceURL as CFURL), pdfDoc.numberOfPages > 0 else {
                throw SourceError.fileCorrupted(reason: String(localized: "Failed to read PDF"))
            }
            let scale: CGFloat = 2.0  // ~2x for retina; readers handle their own downsampling
            var extractedImages: [String] = []
            for pageNumber in 1...pdfDoc.numberOfPages {
                // Each iteration creates a full-page UIImage + CGImage. Without a
                // pool they accumulate until the import finishes and can trip the
                // memory watcher on long PDFs.
                try autoreleasepool {
                    guard let page = pdfDoc.page(at: pageNumber) else { return }
                    let mediaBox = page.getBoxRect(.mediaBox)
                    let pixelSize = CGSize(width: mediaBox.width * scale, height: mediaBox.height * scale)
                    let renderer = UIGraphicsImageRenderer(size: pixelSize)
                    let image = renderer.image { ctx in
                        let cg = ctx.cgContext
                        cg.setFillColor(UIColor.white.cgColor)
                        cg.fill(CGRect(origin: .zero, size: pixelSize))
                        cg.translateBy(x: 0, y: pixelSize.height)
                        cg.scaleBy(x: scale, y: -scale)
                        cg.drawPDFPage(page)
                    }
                    guard let data = image.pngData() else { return }
                    let fileName = String(format: "%04d.png", pageNumber)
                    try data.write(to: chapterDir.appendingPathComponent(fileName))
                    extractedImages.append(fileName)
                }
            }

            guard !extractedImages.isEmpty else {
                throw SourceError.fileCorrupted(reason: String(localized: "Failed to extract PDF pages"))
            }

            let title = sourceURL.deletingPathExtension().lastPathComponent
            return try makeSummary(
                title: title,
                remoteID: remoteID,
                mangaDir: mangaDir,
                chapterDir: chapterDir,
                pages: extractedImages
            )
        }
    }

    // MARK: - MangaSource

    func mangaList(filter: MangaFilter, cursor: String?) async throws -> MangaPage {
        let root = try rootDirectory
        let entries = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var summaries: [MangaSummary] = []
        for entry in entries {
            let manifestURL = entry.appendingPathComponent("manifest.json")
            guard let manifest = try? LocalManifest.read(from: manifestURL) else { continue }
            if let q = filter.query?.lowercased(), !q.isEmpty {
                guard manifest.title.lowercased().contains(q) else { continue }
            }
            summaries.append(summary(forManifest: manifest))
        }
        return MangaPage(items: summaries, endCursor: nil, hasMore: false, totalCount: summaries.count)
    }

    func mangaDetails(slug: String) async throws -> MangaDetails {
        // For local: slug = remoteID
        let manifest = try readManifest(remoteID: slug)
        let summary = summary(forManifest: manifest)
        return MangaDetails(
            summary: summary,
            titleAlt: nil, titleOriginal: nil,
            description: nil, author: nil, artist: nil, publisher: nil,
            year: nil, genres: [], tags: [], preferredReadingMode: nil
        )
    }

    func chapters(mangaID: String) async throws -> [ChapterDTO] {
        guard let (_, remoteID) = MangaSummary.decompose(mangaID, knownSourceIDs: [id]) else {
            throw SourceError.notFound
        }
        let manifest = try readManifest(remoteID: remoteID)
        let root = try rootDirectory
        let createdAt = try fileManager.attributesOfItem(atPath: root.appendingPathComponent(remoteID).path)[.creationDate] as? Date ?? Date()
        return manifest.chapters.map { ch in
            ChapterDTO(
                id: "\(mangaID):\(ch.remoteID)",
                mangaID: mangaID,
                remoteID: ch.remoteID,
                title: ch.title,
                number: ch.number,
                volume: nil,
                language: nil,
                translator: nil,
                publishedAt: createdAt,
                pageCount: ch.pages.count
            )
        }
    }

    func pages(chapterID: String) async throws -> [PageDTO] {
        // chapterID = "{sourceID}:{mangaRemoteID}:{chapterRemoteID}"
        guard let (_, remote) = MangaSummary.decompose(chapterID, knownSourceIDs: [id]) else {
            throw SourceError.notFound
        }
        let parts = remote.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw SourceError.notFound }
        let mangaRemoteID = parts[0]
        let chapterRemoteID = parts[1]
        let manifest = try readManifest(remoteID: mangaRemoteID)
        guard let chapter = manifest.chapters.first(where: { $0.remoteID == chapterRemoteID }) else {
            throw SourceError.notFound
        }
        let chapterDir = try rootDirectory.appendingPathComponent(mangaRemoteID).appendingPathComponent(chapter.remoteID)
        return chapter.pages.enumerated().map { idx, ref in
            PageDTO(
                id: "\(chapterID):\(idx)",
                chapterID: chapterID,
                pageIndex: idx,
                remoteURL: nil,
                localPath: chapterDir.appendingPathComponent(ref),
                width: nil,
                height: nil
            )
        }
    }

    func image(page: PageDTO) async throws -> Data {
        guard let local = page.localPath else { throw SourceError.notFound }
        return try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: local)
        }.value
    }

    // MARK: - Internals

    /// Runs an importer inside a fresh `<uuid>/chapter-1` directory and
    /// removes the whole title directory if it throws, so a corrupt archive
    /// or a full disk doesn't leave a half-extracted orphan behind.
    private func withNewMangaDirectory<T>(
        _ body: (_ remoteID: String, _ mangaDir: URL, _ chapterDir: URL) throws -> T
    ) throws -> T {
        let remoteID = UUID().uuidString
        let mangaDir = try makeMangaDirectory(remoteID: remoteID)
        do {
            let chapterDir = mangaDir.appendingPathComponent("chapter-1", isDirectory: true)
            try fileManager.createDirectory(at: chapterDir, withIntermediateDirectories: true)
            return try body(remoteID, mangaDir, chapterDir)
        } catch {
            try? fileManager.removeItem(at: mangaDir)
            throw error
        }
    }

    /// Delete imported titles that are no longer in the library. Imports
    /// live only here (the original file stays wherever the user picked it
    /// from), so without this every removed title kept its full extracted
    /// copy forever. Directories younger than `minimumAge` are skipped: an
    /// import may still be between extracting and the library insert.
    func removeImports(keeping remoteIDs: Set<String>, minimumAge: TimeInterval = 600) {
        guard let root = try? rootDirectory,
              let entries = try? fileManager.contentsOfDirectory(
                  at: root, includingPropertiesForKeys: [.creationDateKey]
              )
        else { return }
        let cutoff = Date().addingTimeInterval(-minimumAge)
        for entry in entries where !remoteIDs.contains(entry.lastPathComponent) {
            let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            guard created < cutoff else { continue }
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Creates (if needed) the per-title directory that holds the manifest and
    /// chapter folders.
    private func makeMangaDirectory(remoteID: String) throws -> URL {
        let dir = try rootDirectory.appendingPathComponent(remoteID, isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes `manifest.json` for a freshly imported single-chapter file and
    /// returns its summary. All three importers (CBZ/EPUB/PDF) end this way.
    private func makeSummary(
        title: String,
        remoteID: String,
        mangaDir: URL,
        chapterDir: URL,
        pages: [String]
    ) throws -> MangaSummary {
        let manifest = LocalManifest(
            title: title,
            remoteID: remoteID,
            chapters: [LocalManifest.ChapterEntry(
                remoteID: "chapter-1",
                title: nil,
                number: 1,
                pages: pages
            )]
        )
        try manifest.write(to: mangaDir.appendingPathComponent("manifest.json"))
        return MangaSummary(
            id: MangaSummary.compositeID(sourceID: id, remoteID: remoteID),
            sourceID: id,
            remoteID: remoteID,
            slug: nil,
            title: title,
            coverURL: chapterDir.appendingPathComponent(pages[0]),
            rating: nil,
            chaptersCount: 1,
            nsfw: false,
            status: .completed,
            type: nil,
            ageRating: nil,
            formats: []
        )
    }

    /// Every regular file in the archive that looks like a page image.
    private func imagePaths(in archive: Archive) -> [String] {
        archive.compactMap { entry -> String? in
            guard !entry.path.hasSuffix("/") else { return nil }
            // macOS zips carry `__MACOSX/._name.jpg` resource forks and
            // dotfiles that end in an image extension but aren't images.
            let components = entry.path.split(separator: "/")
            guard !components.contains("__MACOSX"),
                  components.last?.hasPrefix(".") == false else { return nil }
            let lower = entry.path.lowercased()
            guard lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
                || lower.hasSuffix(".png") || lower.hasSuffix(".webp") else { return nil }
            return entry.path
        }
    }

    private func readManifest(remoteID: String) throws -> LocalManifest {
        let url = try rootDirectory.appendingPathComponent(remoteID).appendingPathComponent("manifest.json")
        return try LocalManifest.read(from: url)
    }

    private func summary(forManifest manifest: LocalManifest) -> MangaSummary {
        let coverURL = coverURL(forManifest: manifest)
        return MangaSummary(
            id: MangaSummary.compositeID(sourceID: id, remoteID: manifest.remoteID),
            sourceID: id, remoteID: manifest.remoteID, slug: nil,
            title: manifest.title, coverURL: coverURL,
            rating: nil, chaptersCount: manifest.chapters.count,
            nsfw: false, status: .completed, type: nil,
            ageRating: nil, formats: []
        )
    }

    private func coverURL(forManifest manifest: LocalManifest) -> URL? {
        guard let dir = try? rootDirectory.appendingPathComponent(manifest.remoteID),
              let firstChapter = manifest.chapters.first,
              let firstPage = firstChapter.pages.first else { return nil }
        return dir.appendingPathComponent(firstChapter.remoteID).appendingPathComponent(firstPage)
    }
}

// MARK: - Manifest

struct LocalManifest: Codable {
    let title: String
    let remoteID: String
    let chapters: [ChapterEntry]

    struct ChapterEntry: Codable {
        let remoteID: String
        let title: String?
        let number: Double
        let pages: [String]
    }

    func write(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> LocalManifest {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(LocalManifest.self, from: data)
    }
}
