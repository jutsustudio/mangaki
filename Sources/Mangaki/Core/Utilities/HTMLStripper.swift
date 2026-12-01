import Foundation

/// Converts raw editor markup in source descriptions (e.g. `<p class="editor-paragraph">…</p>`)
/// to plain text for SwiftUI `Text`. Regex-based so it can run synchronously during DTO mapping.
enum HTMLStripper {
    static func strip(_ html: String) -> String {
        // Block-closing tags become line breaks before the rest is stripped.
        var s = html
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</p\\s*>", with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</div\\s*>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</li\\s*>", with: "\n", options: .regularExpression)

        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&apos;", "'"), ("&hellip;", "…"),
            ("&mdash;", "—"), ("&ndash;", "–"),
            ("&laquo;", "«"), ("&raquo;", "»"),
            ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&lsquo;", "‘"), ("&rsquo;", "’"),
            ("&times;", "×")
        ]
        for (entity, replacement) in named {
            s = s.replacingOccurrences(of: entity, with: replacement)
        }

        s = decodeNumericEntities(in: s)

        // Collapse whitespace but keep paragraph breaks.
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\t]*\n[ \\t]*", with: "\n", options: .regularExpression)

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeNumericEntities(in s: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return s }
        let ns = s as NSString
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        var result = s
        for match in matches.reversed() {
            let isHex = ns.substring(with: match.range(at: 1)) == "x"
            let digits = ns.substring(with: match.range(at: 2))
            guard let value = UInt32(digits, radix: isHex ? 16 : 10),
                  let scalar = Unicode.Scalar(value),
                  let entityRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(entityRange, with: String(Character(scalar)))
        }
        return result
    }
}
