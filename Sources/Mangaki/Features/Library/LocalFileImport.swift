import Foundation
import UniformTypeIdentifiers

/// Imports CBZ / EPUB / PDF files picked in Files into the Local source and
/// adds them to the library. Shared by Library and onboarding.
enum LocalFileImport {
    static let contentTypes: [UTType] = [.zip, UTType(filenameExtension: "cbz") ?? .zip, .epub, .pdf]

    struct Result {
        var imported = 0
        var lastError: String?
    }

    @MainActor
    static func run(_ urls: [URL], deps: AppDependencies) async -> Result {
        var result = Result()
        guard let importer = deps.sourceRegistry.fileImporter() else { return result }
        for url in urls {
            // Files.app may give us security-scoped URLs.
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let summary = try await importer.importFile(at: url)
                try await deps.mangaRepository.upsert(summary)
                try await deps.mangaRepository.setInLibrary(summary.id, inLibrary: true)
                result.imported += 1
            } catch {
                result.lastError = error.localizedDescription
            }
        }
        return result
    }
}
