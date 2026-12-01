import Foundation

/// Parses ISO 8601 timestamps as emitted by source APIs. Sources are
/// inconsistent — `2022-05-31T03:50:06+00:00` (timezone, no
/// fractional), `2025-09-24T05:02:15.000000Z` (Z + 6-digit
/// fractional), `2026-05-08T18:06:14.326096` (no
/// timezone, 6-digit fractional). One parser handles all of them so DTOs
/// don't each ship their own.
///
/// Strings without a timezone are interpreted as UTC — the only safe
/// default given we don't know what TZ the server's clock was set to.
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

    /// Fallback DateFormatters for the no-timezone variants some APIs
    /// emit. Listed from most specific to least; the first one
    /// that parses wins. All assume UTC.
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

    /// `nil` for nil / empty / unrecognized input. Never throws.
    static func parse(_ string: String?) -> Date? {
        guard let s = string, !s.isEmpty else { return nil }

        // Fast path — ISO8601DateFormatter handles the well-formed cases
        // (`+00:00`, or `Z`). It accepts arbitrary
        // fractional-second precision when `.withFractionalSeconds` is on.
        if let d = withFractionalSeconds.date(from: s) { return d }
        if let d = withoutFractionalSeconds.date(from: s) { return d }

        // Slow path — strings without a timezone. Try
        // each known format in order of specificity; first match wins.
        for f in noTimezoneFormatters {
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
