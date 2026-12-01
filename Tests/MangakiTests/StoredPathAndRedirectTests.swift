import XCTest
@testable import Mangaki

/// File locations survive a container move, and Basic credentials never
/// follow a redirect to another origin.
final class StoredPathAndRedirectTests: XCTestCase {
    private var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    func testPathsUnderApplicationSupportAreStoredRelative() {
        let page = appSupport.appendingPathComponent("Mangaki/manga/m1/c1/0001.jpg")
        let stored = AppDirectories.storedPath(for: page)
        XCTAssertEqual(stored, "Mangaki/manga/m1/c1/0001.jpg")
        XCTAssertEqual(AppDirectories.resolve(storedPath: stored).path, page.path)
    }

    func testLegacyAbsolutePathIsReanchoredOnCurrentContainer() {
        let legacy = "/var/mobile/Containers/Data/Application/OLD-UUID/Library/Application Support/Mangaki/manga/m1/c1/0001.jpg"
        XCTAssertEqual(
            AppDirectories.resolve(storedPath: legacy).path,
            appSupport.appendingPathComponent("Mangaki/manga/m1/c1/0001.jpg").path
        )
    }

    func testRebasePassesRemoteURLsThrough() {
        let remote = URL(string: "http://192.168.1.5:25600/api/v1/series/1/thumbnail")!
        XCTAssertEqual(AppDirectories.rebase(remote), remote)
    }

    func testAuthorizationKeptOnSameOriginAndHttpsUpgrade() {
        let base = URL(string: "http://nas.local/api/v1/books/1/pages/1")!
        XCTAssertTrue(RedirectAuthGuard.keepsAuth(from: base, to: URL(string: "http://NAS.local:80/other")!))
        XCTAssertTrue(RedirectAuthGuard.keepsAuth(from: base, to: URL(string: "https://nas.local/other")!))
    }

    func testAuthorizationStrippedOnCrossOriginRedirect() {
        let base = URL(string: "http://nas.local:25600/api/v1/books/1/pages/1")!
        var request = URLRequest(url: URL(string: "https://cdn.example.com/page.jpg")!)
        request.setValue("Basic secret", forHTTPHeaderField: "Authorization")
        let sanitized = RedirectAuthGuard.sanitized(request, from: base)
        XCTAssertNil(sanitized.value(forHTTPHeaderField: "Authorization"))

        var samePortChange = URLRequest(url: URL(string: "http://nas.local:8080/x")!)
        samePortChange.setValue("Basic secret", forHTTPHeaderField: "Authorization")
        XCTAssertNil(RedirectAuthGuard.sanitized(samePortChange, from: base).value(forHTTPHeaderField: "Authorization"))
    }
}
