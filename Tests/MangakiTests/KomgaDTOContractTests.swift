import XCTest
@testable import Mangaki

/// Field names of Komga's series and book DTOs. A misspelled key decodes to
/// `nil` silently, and the title page loses its authors, reading mode or age
/// rating without any error. The JSON follows Komga's `SeriesDto`/`BookDto`
/// (plus `metadata.type`, which the self-hosted replacement adds).
final class KomgaDTOContractTests: XCTestCase {
    func testSeriesDecodesMetadataAndAggregatedBookMetadata() throws {
        let json = #"""
        {"id":"S1","name":"folder","booksCount":2,
         "metadata":{"status":"ONGOING","title":"Neon Koi","summary":"s",
           "readingDirection":"WEBTOON","publisher":"p","ageRating":16,
           "genres":["action"],"tags":["dungeon"],"type":"manhwa",
           "alternateTitles":[{"label":"ko","title":"나 혼자만 레벨업"}]},
         "booksMetadata":{"authors":[{"name":"Chugong","role":"writer"},
           {"name":"DUBU","role":"penciller"}],"releaseDate":"2018-03-04"}}
        """#
        let series = try JSONDecoder().decode(KomgaSeries.self, from: Data(json.utf8))
        XCTAssertEqual(series.metadata?.readingDirection, "WEBTOON")
        XCTAssertEqual(series.metadata?.ageRating, 16)
        XCTAssertEqual(series.metadata?.type, "manhwa")
        XCTAssertEqual(series.metadata?.alternateTitles?.map(\.title), ["나 혼자만 레벨업"])
        XCTAssertEqual(series.booksMetadata?.authors?.map(\.role), ["writer", "penciller"])
        XCTAssertEqual(series.booksMetadata?.releaseDate, "2018-03-04")
    }

    func testBookKeepsFractionalChapterNumber() throws {
        let json = #"""
        {"id":"B1","name":"0010.5","number":11,"media":{"pagesCount":40},
         "metadata":{"title":"Ch. 10.5","number":"10.5","numberSort":10.5,
           "releaseDate":"2024-03-14","authors":[{"name":"Team X","role":"translator"}]}}
        """#
        let book = try JSONDecoder().decode(KomgaBook.self, from: Data(json.utf8))
        XCTAssertEqual(book.metadata?.numberSort, 10.5)
        XCTAssertEqual(book.metadata?.authors?.first?.role, "translator")
    }
}
