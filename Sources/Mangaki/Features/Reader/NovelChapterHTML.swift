import Foundation

/// Renders the dark-themed HTML shell used by `NovelReaderViewController`
/// to display light-novel chapter content. The shell wraps the JS-emitted
/// body HTML with a chapter header, end-of-chapter navigation card, and
/// the app's design-token styling. Kept as a separate type so the view
/// controller stays focused on UIKit lifecycle.
enum NovelChapterHTML {
    /// Prev / next chapter metadata for the end-of-chapter nav card.
    struct NavCopy {
        let hasPrev: Bool
        let hasNext: Bool
        let prevTitle: String?
        let nextTitle: String?

        static let none = NavCopy(hasPrev: false, hasNext: false, prevTitle: nil, nextTitle: nil)
    }

    /// Empty-state HTML — shown briefly while content is being fetched.
    static func loadingPlaceholder() -> String {
        let label = String(localized: "Loading…")
        return page(
            title: "",
            body: "<p style=\"text-align:center;opacity:0.5;margin-top:40vh\">\(label)</p>",
            nav: .none,
            fontSize: .medium
        )
    }

    /// Full chapter page: header + article body + end-of-chapter card.
    /// `language` is the chapter's BCP 47 code; it picks the hyphenation
    /// dictionary, so it is left out when the source does not name one.
    static func page(
        title: String, body: String, nav: NavCopy, fontSize: NovelFontSize, language: String? = nil
    ) -> String {
        let escapedTitle = escape(title)
        let lang = language.flatMap { ["", "multi", "any"].contains($0) ? nil : " lang=\"\(escape($0))\"" } ?? ""
        let header = title.isEmpty
            ? ""
            : "<header class=\"chapter-head\"><div class=\"eyebrow\">\(String(localized: "Chapter"))</div><h1>\(escapedTitle)</h1></header>"
        return """
        <!doctype html>
        <html\(lang)>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>\(escapedTitle)</title>
        <style>:root { --font-size-base: \(fontSize.cssBasePx)px; }\(css)</style>
        </head>
        <body>
          \(header)
          <article class="chapter-body">\(sanitize(body))</article>
          \(footer(nav: nav))
        </body>
        </html>
        """
    }

    /// Source chapter bodies are untrusted markup. JS is disabled in the
    /// web view, so this isn't an XSS boundary — it's a layout one: a stray
    /// `<script>`, `<style>` or `<base>` from the source would otherwise
    /// restyle or break the whole shell, not just the fragment.
    private static func sanitize(_ html: String) -> String {
        var result = html
        for regex in blockedTagRegexes {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
    }

    private static let blockedTagRegexes: [NSRegularExpression] = {
        let tags = ["script", "style", "iframe", "object", "embed", "link", "meta", "base", "form", "noscript"]
        let options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]
        var regexes: [NSRegularExpression] = []
        for tag in tags {
            let patterns = [
                "<\(tag)\\b[^>]*>.*?</\(tag)\\s*>",   // paired element, drop its content too
                "</?\(tag)\\b[^>]*/?>"               // anything left (unclosed / stray closing)
            ]
            for pattern in patterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: options) {
                    regexes.append(regex)
                }
            }
        }
        return regexes
    }()

    private static func footer(nav: NavCopy) -> String {
        let prevClass = nav.hasPrev ? "btn" : "btn disabled"
        let nextClass = nav.hasNext ? "btn primary" : "btn primary disabled"
        let prevTitle = nav.prevTitle.map(escape) ?? String(localized: "No previous chapter")
        let nextTitle = nav.nextTitle.map(escape) ?? String(localized: "This is the last chapter")
        let endLabel  = String(localized: "End of chapter")
        let prevLabel = String(localized: "← Previous")
        let nextLabel = String(localized: "Next →")
        return """
        <footer class="chapter-foot">
          <div class="done">\(endLabel)</div>
          <div class="nav">
            <a class="\(prevClass)" href="mangaki://prev">
              <span class="label">\(prevLabel)</span>
              <span class="title">\(prevTitle)</span>
            </a>
            <a class="\(nextClass)" href="mangaki://next">
              <span class="label">\(nextLabel)</span>
              <span class="title">\(nextTitle)</span>
            </a>
          </div>
        </footer>
        """
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Dark-theme stylesheet aligned with the app's design tokens
    /// (`#121110` bg, `#F2E8D9` paper text, `#EC4E33` seal accent). Book-style
    /// typography: justified paragraphs hyphenated in the chapter's language,
    /// drop-cap on the opening paragraph, comfortable line-height.
    private static let css = """
      :root {
        --bg:         #121110;
        --bg-soft:    #1B1917;
        --bg-card:    #24211E;
        --ink:        #F2E8D9;
        --ink-soft:   #E8DECF;
        --ink-mute:   rgba(242,232,217,0.58);
        --rule:       rgba(255,255,255,0.08);
        --rule-strong:rgba(255,255,255,0.16);
        --accent:     #EC4E33;
        --accent-hi:  #F06A52;
        --accent-tint:rgba(236,78,51,0.12);
      }
      html { background: var(--bg); }
      body {
        background: var(--bg);
        color: var(--ink-soft);
        margin: 0 auto;
        padding: 84px 24px 72px;
        max-width: 680px;
        /* Base font-size comes from `--font-size-base`, set per-render by
           the Swift shell so the user's `NovelFontSize` pick applies. */
        font: var(--font-size-base)/1.72 -apple-system-ui-serif, "Charter", "Iowan Old Style", Georgia, "Times New Roman", serif;
        font-feature-settings: "kern", "liga", "calt";
        -webkit-text-size-adjust: 100%;
        -webkit-font-smoothing: antialiased;
        text-rendering: optimizeLegibility;
        word-spacing: 0.01em;
      }
      @media (min-width: 480px) {
        body { padding: 96px 44px 88px; line-height: 1.78; }
      }

      /* Chapter title */
      .chapter-head {
        text-align: center;
        margin: 0 0 2.4em;
        padding-bottom: 1.6em;
        border-bottom: 1px solid var(--rule);
      }
      .chapter-head .eyebrow {
        font-family: -apple-system, system-ui, sans-serif;
        font-size: 11px;
        letter-spacing: 0.22em;
        font-weight: 600;
        color: var(--accent);
        text-transform: uppercase;
        margin-bottom: 0.8em;
      }
      .chapter-head h1 {
        font-family: -apple-system, system-ui, sans-serif;
        font-size: 23px;
        font-weight: 600;
        line-height: 1.25;
        margin: 0;
        color: var(--ink);
        letter-spacing: -0.012em;
      }

      /* Headings inside the body (rare in novels). */
      article h1, article h2, article h3, article h4, article h5, article h6 {
        font-family: -apple-system, system-ui, sans-serif;
        color: var(--ink);
        font-weight: 600;
        margin: 1.8em 0 0.6em;
        line-height: 1.3;
      }
      article h1 { font-size: 1.35em }
      article h2 { font-size: 1.2em }
      article h3 { font-size: 1.08em }

      p {
        margin: 0 0 1.1em;
        text-align: justify;
        text-justify: inter-word;
        hyphens: auto;
        -webkit-hyphens: auto;
        hyphenate-limit-chars: 6 3 3;
        -webkit-hyphenate-limit-before: 3;
        -webkit-hyphenate-limit-after: 3;
        text-indent: 1.5em;
        orphans: 2;
        widows: 2;
      }
      article > p:first-of-type { text-indent: 0; }
      article > p:first-of-type::first-letter {
        font-family: -apple-system-ui-serif, Georgia, "Times New Roman", serif;
        font-size: 3.6em;
        font-weight: 600;
        float: left;
        line-height: 0.88;
        margin: 0.04em 0.12em 0 -0.04em;
        color: var(--accent);
      }
      em, i { color: var(--ink); }
      strong, b { color: var(--ink); font-weight: 600; }

      blockquote {
        border-left: 3px solid var(--accent);
        margin: 1.6em 0;
        padding: 0.5em 1.1em;
        color: var(--ink-mute);
        font-style: italic;
        background: var(--accent-tint);
        border-radius: 0 6px 6px 0;
      }
      blockquote p { text-indent: 0; margin-bottom: 0.5em; }
      a { color: var(--accent); text-decoration: none; }
      a:active { color: var(--accent-hi); }
      .ranobe-img, img {
        max-width: 100%;
        height: auto;
        display: block;
        margin: 1.6em auto;
        border-radius: 6px;
        box-shadow: 0 4px 16px rgba(0,0,0,0.4);
      }
      hr {
        border: none;
        border-top: 1px solid var(--rule);
        margin: 2.4em 32%;
      }
      p:empty { display: none; }
      ul, ol { padding-left: 1.6em; }
      li { margin: 0.4em 0; }

      /* End-of-chapter card. */
      .chapter-foot {
        margin: 3em -22px -64px;
        padding: 2em 22px 4em;
        background: linear-gradient(180deg, transparent 0%, var(--bg-soft) 50%, var(--bg-soft) 100%);
        border-top: 1px solid var(--rule);
        font-family: -apple-system, system-ui, sans-serif;
      }
      .chapter-foot .done {
        text-align: center;
        font-size: 12px;
        letter-spacing: 0.16em;
        text-transform: uppercase;
        color: var(--ink-mute);
        margin-bottom: 1.4em;
        font-weight: 600;
      }
      .chapter-foot .nav {
        display: flex;
        gap: 10px;
        flex-direction: column;
      }
      .chapter-foot a.btn {
        display: block;
        background: var(--bg-card);
        border: 1px solid var(--rule-strong);
        border-radius: 12px;
        padding: 14px 18px;
        color: var(--ink);
        text-decoration: none;
        transition: background 0.15s ease;
      }
      .chapter-foot a.btn:active { background: var(--accent-tint); }
      .chapter-foot a.btn.primary {
        background: var(--accent);
        border-color: var(--accent);
        color: #fff;
      }
      .chapter-foot a.btn.primary:active { background: var(--accent-hi); }
      .chapter-foot .btn .label {
        font-size: 11px;
        letter-spacing: 0.14em;
        font-weight: 600;
        text-transform: uppercase;
        opacity: 0.7;
        margin-bottom: 4px;
        display: block;
      }
      .chapter-foot .btn.primary .label { opacity: 0.85; }
      .chapter-foot .btn .title {
        font-size: 15px;
        font-weight: 500;
        line-height: 1.35;
        display: block;
      }
      .chapter-foot .btn.disabled {
        opacity: 0.35;
        pointer-events: none;
      }
      @media (min-width: 480px) {
        .chapter-foot { margin: 3em -36px -80px; padding: 2.4em 36px 4.4em; }
        .chapter-foot .nav { flex-direction: row; }
        .chapter-foot a.btn { flex: 1; }
      }
    """
}
