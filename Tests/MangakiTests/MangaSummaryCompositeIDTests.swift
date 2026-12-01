import XCTest
@testable import Mangaki

/// Composite IDs are the primary key of everything the app caches
/// (`"{sourceID}:{remoteID}"`). Splitting at the first colon breaks personal
/// servers: their source ID is itself `"<kind>:<uuid>"`, so
/// `"komga:<uuid>:<series>"` used to decompose into `("komga", "<uuid>:<series>")`
/// and no Komga title could be resolved back to its source.
final class MangaSummaryCompositeIDTests: XCTestCase {
    /// The shape `PersonalServerConfig.sourceID` produces.
    private let komga = "\(PersonalServerKind.komga.rawValue):0F0F0F0F-AAAA-BBBB-CCCC-1234567890AB"

    func testRoundTrips() {
        // (sourceID, remoteID, registry passed to decompose; nil = no registry)
        let cases: [(String, String, [String]?)] = [
            // Extension ids are free-form; only the first separator is the prefix.
            ("example", "abc-123", nil),
            ("example", "author/slug:part", ["example"]),
            // Without a registry (hot chapter-mapping loops) Komga ids are
            // recognised structurally by the UUID.
            (komga, "SERIES-UUID", nil),
            // With one, the longest registered prefix wins, even when the
            // remote id has its own colon or the server id is not a UUID.
            (komga, "SERIES-UUID", ["local", komga]),
            (komga, "series:book", [komga]),
            ("komga:home-server", "SERIES-UUID", ["komga:home-server"]),
        ]
        for (sourceID, remoteID, registry) in cases {
            let id = MangaSummary.compositeID(sourceID: sourceID, remoteID: remoteID)
            XCTAssertEqual(id, "\(sourceID):\(remoteID)")
            let parts = registry.map { MangaSummary.decompose(id, knownSourceIDs: $0) }
                ?? MangaSummary.decompose(id)
            XCTAssertEqual(parts?.sourceID, sourceID, id)
            XCTAssertEqual(parts?.remoteID, remoteID, id)
        }
    }

    func testUnregisteredSourceFallsBackToFirstColonSplit() {
        // An extension that failed to register must still split; otherwise
        // its chapter ids become unresolvable.
        let parts = MangaSummary.decompose("nosuchext:chapter-7", knownSourceIDs: ["local", komga])
        XCTAssertEqual(parts?.sourceID, "nosuchext")
        XCTAssertEqual(parts?.remoteID, "chapter-7")
    }

    func testMalformedIDsReturnNil() {
        for raw in ["nodelimiter", "", "example:", ":abc-123", "local:"] {
            XCTAssertNil(MangaSummary.decompose(raw), "\(raw.debugDescription) must not resolve")
        }
    }
}
