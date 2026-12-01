import Foundation
import XCTest

/// Every translation in the String Catalogs must carry the same format
/// specifiers as its English source: a missing or retyped `%@`/`%lld` crashes
/// or garbles `String(format:)` at runtime. Untranslated keys are skipped, so
/// this test never fails just because a language is incomplete
/// (`scripts/l10n.py check` covers coverage).
final class LocalizationSpecifierTests: XCTestCase {
    private static let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Mangaki/Resources")

    func testLocalizableSpecifiersMatchSource() throws {
        try assertSpecifiersMatch(in: "Localizable.xcstrings")
    }

    func testInfoPlistSpecifiersMatchSource() throws {
        try assertSpecifiersMatch(in: "InfoPlist.xcstrings")
    }

    func testSignatureTreatsPositionalAndSequentialAlike() {
        XCTAssertEqual(Self.signature("%@ of %lld"), Self.signature("%2$lld из %1$@"))
        XCTAssertNotEqual(Self.signature("%@"), Self.signature("%lld"))
        XCTAssertNotEqual(Self.signature("%@ %@"), Self.signature("%@"))
    }

    private func assertSpecifiersMatch(in file: String) throws {
        let data = try Data(contentsOf: Self.resources.appendingPathComponent(file))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        var checked = 0
        for (key, entry) in strings {
            let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let source = Self.units(of: locs["en"]) ?? ["": key]
            for (lang, loc) in locs where lang != "en" {
                for (path, text) in Self.units(of: loc) ?? [:] {
                    // A plural category English lacks ("few", "many") compares with "other".
                    let reference = source[path] ?? source[Self.otherPath(path)] ?? source[""] ?? key
                    XCTAssertEqual(
                        Self.signature(text), Self.signature(reference),
                        "\(file) [\(lang)] \(key) \(path): \"\(text)\" vs \"\(reference)\""
                    )
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 0, "no translations found in \(file)")
    }

    /// Flattens a localization into path → text: "" for the main string,
    /// "plural.one" for plural variants, "name.one" for substitution variants.
    private static func units(of loc: [String: Any]?) -> [String: String]? {
        guard let loc else { return nil }
        var out: [String: String] = [:]
        if let unit = loc["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
            out[""] = value
        }
        if let plural = (loc["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] {
            for (cat, v) in plural { out["plural.\(cat)"] = (v["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        for (name, sub) in loc["substitutions"] as? [String: [String: Any]] ?? [:] {
            let plural = (sub["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
            for (cat, v) in plural { out["\(name).\(cat)"] = (v["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        return out
    }

    private static func otherPath(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return path }
        return path[..<dot] + ".other"
    }

    private static let specifier = try! NSRegularExpression(pattern:
        "%%|%#@(\\w+)@|%arg|%(?:(\\d+)\\$)?[-+ 0#']*(?:\\d+|\\*)?(?:\\.(?:\\d+|\\*))?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfFeEgGaAcCsSp])")

    /// Sorted, position-normalized specifiers; mirrors `specifiers()` in scripts/l10n.py.
    static func signature(_ text: String) -> [String] {
        let ns = text as NSString
        var sequential = 0
        var result: [String] = []
        for m in specifier.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: m.range)
            func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            if token == "%%" || token == "%arg" {
                result.append(token)
            } else if let sub = group(1) {
                result.append("%#@\(sub)@")
            } else {
                sequential += 1
                let position = group(2).flatMap(Int.init) ?? sequential
                var length = group(3) ?? ""
                var conv = group(4) ?? ""
                if "dDiuU".contains(conv) { length = "ll"; conv = "d" }
                result.append("\(position):\(length)\(conv)")
            }
        }
        return result.sorted()
    }
}
