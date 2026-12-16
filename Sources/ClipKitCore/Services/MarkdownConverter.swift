import AppKit
import Foundation

/// Pure Swift HTML / RTF → Markdown converter and dynamic fenced code block formatter.
public enum MarkdownConverter {
    /// Converts a `ClipItem` (HTML / RTF / plain text / URL) into clean Markdown text.
    public static func convert(item: ClipItem, assetStore: AssetStore) -> String {
        switch item.contentType {
        case .html:
            if let richFile = item.richDataFilename,
               let data = assetStore.loadRichData(filename: richFile),
               let html = decodeHTMLString(from: data),
               let md = htmlToMarkdown(html),
               !md.isEmpty {
                return md
            }
            return item.plainText

        case .rtf:
            if let richFile = item.richDataFilename,
               let rtfData = assetStore.loadRichData(filename: richFile),
               let html = rtfDataToHTMLString(rtfData),
               let md = htmlToMarkdown(html),
               !md.isEmpty {
                return md
            }
            return item.plainText

        case .file:
            return item.filePaths.joined(separator: "\n")

        case .url:
            let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return "[\(title)](\(trimmed))"
            }
            return trimmed

        default:
            return item.plainText
        }
    }

    /// Wraps code in a fenced Markdown code block using a fence longer than any consecutive backticks inside the code.
    public static func wrapFencedCode(_ code: String, language: String = "") -> String {
        let trimmedEnd = code.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\\n+$", with: "", options: .regularExpression)
        var maxRun = 0
        var currentRun = 0
        for ch in trimmedEnd {
            if ch == "`" {
                currentRun += 1
                if currentRun > maxRun { maxRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(3, maxRun + 1))
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(fence)\(lang)\n\(trimmedEnd)\n\(fence)"
    }

    // MARK: - HTML / RTF Parsing

    private static func decodeHTMLString(from data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func rtfDataToHTMLString(_ rtfData: Data) -> String? {
        var docAttrs: NSDictionary?
        guard let attributed = try? NSAttributedString(
            data: rtfData,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: &docAttrs
        ) else {
            return nil
        }
        let range = NSRange(location: 0, length: attributed.length)
        guard let htmlData = try? attributed.data(
            from: range,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
        ) else {
            return nil
        }
        return decodeHTMLString(from: htmlData)
    }

    public static func htmlToMarkdown(_ rawHTML: String) -> String? {
        var s = rawHTML.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip head, style, script, and HTML comments
        s = replaceRegex(s, pattern: "(?is)<head\\b[^>]*>.*?</head>", with: "")
        s = replaceRegex(s, pattern: "(?is)<style\\b[^>]*>.*?</style>", with: "")
        s = replaceRegex(s, pattern: "(?is)<script\\b[^>]*>.*?</script>", with: "")
        s = replaceRegex(s, pattern: "(?is)<!--.*?-->", with: "")

        // Preformatted code blocks first (preserve inner newlines & protect from inline rules)
        var codePlaceholders: [String: String] = [:]
        s = replaceRegexUsingBlock(s, pattern: "(?is)<pre\\b[^>]*>(.*?)</pre>") { groups in
            let inner = stripAllTags(groups[1])
            let decoded = decodeHTMLEntities(inner)
            let token = "CLIPKITMDPRE\(codePlaceholders.count)TOKEN"
            codePlaceholders[token] = "\n\n" + wrapFencedCode(decoded) + "\n\n"
            return token
        }

        // Inline code
        s = replaceRegexUsingBlock(s, pattern: "(?is)<code\\b[^>]*>(.*?)</code>") { groups in
            let inner = decodeHTMLEntities(stripAllTags(groups[1]))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !inner.isEmpty else { return "" }
            if inner.contains("`") {
                return "`` \(inner) ``"
            }
            return "`\(inner)`"
        }

        // Headings h1..h6
        for level in 1...6 {
            let prefix = String(repeating: "#", count: level)
            s = replaceRegexUsingBlock(s, pattern: "(?is)<h\(level)\\b[^>]*>(.*?)</h\(level)>") { groups in
                let text = collapseInlineWhitespace(stripAllTags(groups[1]))
                guard !text.isEmpty else { return "" }
                return "\n\n\(prefix) \(text)\n\n"
            }
        }

        // Links
        s = replaceRegexUsingBlock(s, pattern: "(?is)<a\\b[^>]*href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>") { groups in
            let href = decodeHTMLEntities(groups[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = collapseInlineWhitespace(stripAllTags(groups[2]))
            guard !href.isEmpty else { return label }
            if label.isEmpty || label == href { return href }
            return "[\(label)](\(href))"
        }

        // Images with alt
        s = replaceRegexUsingBlock(s, pattern: "(?is)<img\\b[^>]*alt\\s*=\\s*[\"']([^\"']*)[\"'][^>]*src\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>") { groups in
            let alt = decodeHTMLEntities(groups[1])
            let src = decodeHTMLEntities(groups[2])
            return "![\(alt)](\(src))"
        }
        s = replaceRegexUsingBlock(s, pattern: "(?is)<img\\b[^>]*src\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>") { groups in
            let src = decodeHTMLEntities(groups[1])
            return "![](\(src))"
        }

        // Bold & Italic
        s = replaceRegexUsingBlock(s, pattern: "(?is)<(?:strong|b)\\b[^>]*>(.*?)</(?:strong|b)>") { groups in
            let inner = collapseInlineWhitespace(groups[1])
            return inner.isEmpty ? "" : "**\(inner)**"
        }
        s = replaceRegexUsingBlock(s, pattern: "(?is)<(?:em|i)\\b[^>]*>(.*?)</(?:em|i)>") { groups in
            let inner = collapseInlineWhitespace(groups[1])
            return inner.isEmpty ? "" : "*\(inner)*"
        }
        s = replaceRegexUsingBlock(s, pattern: "(?is)<(?:del|s|strike)\\b[^>]*>(.*?)</(?:del|s|strike)>") { groups in
            let inner = collapseInlineWhitespace(groups[1])
            return inner.isEmpty ? "" : "~~\(inner)~~"
        }

        // Blockquotes
        s = replaceRegexUsingBlock(s, pattern: "(?is)<blockquote\\b[^>]*>(.*?)</blockquote>") { groups in
            let text = stripAllTags(groups[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return "" }
            let quoted = text.components(separatedBy: "\n").map { "> \($0.trimmingCharacters(in: .whitespaces))" }.joined(separator: "\n")
            return "\n\n\(quoted)\n\n"
        }

        // Ordered & unordered lists
        s = replaceRegexUsingBlock(s, pattern: "(?is)<ol\\b[^>]*>(.*?)</ol>") { groups in
            var idx = 0
            let items = replaceRegexUsingBlock(groups[1], pattern: "(?is)<li\\b[^>]*>(.*?)</li>") { liGroups in
                idx += 1
                let text = collapseInlineWhitespace(stripAllTags(liGroups[1]))
                return text.isEmpty ? "" : "\n\(idx). \(text)"
            }
            return "\n\n" + stripAllTags(items).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        }
        s = replaceRegexUsingBlock(s, pattern: "(?is)<ul\\b[^>]*>(.*?)</ul>") { groups in
            let items = replaceRegexUsingBlock(groups[1], pattern: "(?is)<li\\b[^>]*>(.*?)</li>") { liGroups in
                let text = collapseInlineWhitespace(stripAllTags(liGroups[1]))
                return text.isEmpty ? "" : "\n- \(text)"
            }
            return "\n\n" + stripAllTags(items).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        }
        s = replaceRegexUsingBlock(s, pattern: "(?is)<li\\b[^>]*>(.*?)</li>") { groups in
            let text = collapseInlineWhitespace(stripAllTags(groups[1]))
            return text.isEmpty ? "" : "\n- \(text)"
        }

        // Line breaks, horizontal rules, and block containers
        s = replaceRegex(s, pattern: "(?is)<hr\\b[^>]*/?>", with: "\n\n---\n\n")
        s = replaceRegex(s, pattern: "(?is)<br\\b[^>]*/?>", with: "\n")
        s = replaceRegex(s, pattern: "(?is)</(?:p|div|section|article|tr|header|footer)>", with: "\n\n")
        s = replaceRegex(s, pattern: "(?is)<t[dh]\\b[^>]*>", with: " ")
        s = replaceRegex(s, pattern: "(?is)</t[dh]>", with: " | ")

        // Strip any remaining HTML tags and decode entities
        s = stripAllTags(s)
        s = decodeHTMLEntities(s)

        // Restore preformatted code blocks
        for (token, block) in codePlaceholders {
            s = s.replacingOccurrences(of: token, with: block)
        }

        // Normalize whitespace: trim trailing spaces per line and collapse >=3 blank lines to 2
        let normalizedLines = s
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        var collapsed: [String] = []
        var blankRun = 0
        for line in normalizedLines {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 { collapsed.append("") }
            } else {
                blankRun = 0
                collapsed.append(line)
            }
        }
        let result = collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func stripAllTags(_ input: String) -> String {
        replaceRegex(input, pattern: "(?is)<[^>]+>", with: "")
    }

    private static func collapseInlineWhitespace(_ input: String) -> String {
        replaceRegex(input, pattern: "\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceRegex(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func replaceRegexUsingBlock(
        _ input: String,
        pattern: String,
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                groups.append(r.location != NSNotFound ? ns.substring(with: r) : "")
            }
            let replacement = transform(groups)
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        var out = input
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")

        out = replaceRegexUsingBlock(out, pattern: "&#(\\d+);") { groups in
            guard let code = UInt32(groups[1]), let scalar = UnicodeScalar(code) else { return groups[0] }
            return String(scalar)
        }
        out = replaceRegexUsingBlock(out, pattern: "&#x([0-9a-fA-F]+);") { groups in
            guard let code = UInt32(groups[1], radix: 16), let scalar = UnicodeScalar(code) else { return groups[0] }
            return String(scalar)
        }
        return out
    }
}
