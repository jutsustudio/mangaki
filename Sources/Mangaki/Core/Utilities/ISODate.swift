import Foundation

/// Parses the inconsistent ISO 8601 variants source APIs emit:
/// `2022-05-31T03:50:06+00:00`, `2025-09-24T05:02:15.000000Z` and
/// `2026-05-08T18:06:14.326096` (no timezone).
///
/// Strings without a timezone are read as UTC: the server's clock zone is unknown.
enum ISODate {
    private static let withFractionalSeconds: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let withoutFractionalSeconds: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// No-timezone variants, most specific first; the first match wins. All UTC.
    private static let noTimezoneFormatters: [DateFormatter] = {
        let formats = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
            "yyyy-MM-dd'T'HH:mm:ss.SSS",
            "yyyy-MM-dd'T'HH:mm:ss"
        ]
        return formats.map { fmt in
            let f = DateFormatter()
            f.dateFormat = fmt
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            return f
        }
    }()

    static func parse(_ string: String?) -> Date? {
        guard let s = string, !s.isEmpty else { return nil }

        // ISO8601DateFormatter accepts any fractional-second precision with `.withFractionalSeconds`.
        if let d = withFractionalSeconds.date(from: s) { return d }
        if let d = withoutFractionalSeconds.date(from: s) { return d }

        // Strings without a timezone.
        for f in noTimezoneFormatters {
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
